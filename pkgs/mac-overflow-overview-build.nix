{
  lib,
  stdenv,
  swift,
  python3,
  apple-sdk_14,
  plugins ? null,
  pluginSources ? { },
  extraFrameworks ? [ ],
}:

let
  inherit (lib) attrNames concatStringsSep escapeShellArg escapeShellArgs filterAttrs isDerivation isPath mapAttrsToList;
  identifier = name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null;
  first = predicate: lib.head (lib.filter predicate (attrNames pluginSources));
  external = attrNames pluginSources;
  builtInPlugins = attrNames (filterAttrs (_: kind: kind == "directory") (builtins.readDir ./mac-overflow-overview/plugins));
  selected = if plugins == null then builtInPlugins ++ external else plugins;
  barEnabled = selected != [ ];
  frameworks = concatStringsSep " " (map (name: "-framework ${escapeShellArg name}") extraFrameworks);
in
assert builtins.all identifier external
  || throw "pluginSources name '${first (name: !identifier name)}' is not a Swift identifier";
assert plugins == null || builtins.all (name: builtins.elem name plugins) external
  || throw "pluginSources names ${first (name: !builtins.elem name plugins)}, which is not in plugins";
assert builtins.all (name: !builtins.elem name builtInPlugins) external
  || throw "plugin ${first (name: builtins.elem name builtInPlugins)} exists as both a built-in and an external source";
assert builtins.all (source: isPath source || isDerivation source) (lib.attrValues pluginSources)
  || throw "pluginSources.${first (name: !isPath pluginSources.${name} && !isDerivation pluginSources.${name})} is neither a path nor a derivation";
stdenv.mkDerivation (finalAttrs: {
  pname = "mac-overflow-overview";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./mac-overflow-overview;
    fileset = lib.fileset.unions (map (entry: ./mac-overflow-overview + "/${entry}") [
      "Sources"
      "plugins"
      "tools"
      "tests"
      "README.md"
      "docs/development.md"
      "Package.swift"
      "embed-svg.py"
    ]);
  };

  nativeBuildInputs = [ swift python3 ];
  buildInputs = [ apple-sdk_14 ];
  settingsSchema = ./mac-overflow-overview-settings.nix;

  buildPhase = ''
    runHook preBuild

    install -d external
    ${concatStringsSep "\n" (mapAttrsToList (name: source: "cp -R -L ${source} external/${name}") pluginSources)}
    for name in ${escapeShellArgs external}; do
      if [ -z "$(find "external/$name" -name '*.swift' | head -n 1)" ]; then
        echo "plugin $name has no Swift file under external/$name"
        exit 1
      fi
    done
    plugins=( ${escapeShellArgs selected} )
    export OVERFLOW_PLUGINS="''${plugins[*]}"
    export OVERFLOW_BAR=${if barEnabled then "1" else "0"}
    python3 tools/plugin-list.py --check
    python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
    python3 tools/plugin-list.py --emit-suites > tests/InstalledPluginSuites.swift
    python3 tools/plugin-list.py --emit-optional-suites > Sources/OverflowSelfTests/OptionalSuites.swift
    kit=( $(find Sources/OverflowKit -name '*.swift' | sort) )
    selftests=( $(find Sources/OverflowSelfTests -name '*.swift' | sort) )
    ${lib.optionalString (!barEnabled) ''
      kit=( $(printf '%s\n' "''${kit[@]}" | grep -v '^Sources/OverflowKit/Bar/') )
      selftests=( $(printf '%s\n' "''${selftests[@]}" | grep -v '^Sources/OverflowSelfTests/Bar/') )
    ''}
    mkdir -p modules/api modules/plugins modules/suites
    swiftc -O -wmo -enable-testing -parse-as-library -module-name OverflowKit \
      -emit-module -emit-module-path modules/api/OverflowKit.swiftmodule \
      -emit-object -o OverflowKit.o \
      ''${kit[@]}
    swiftc -O -wmo -enable-testing -parse-as-library -module-name OverflowSelfTests \
      -I modules/api \
      -emit-module -emit-module-path modules/api/OverflowSelfTests.swiftmodule \
      -emit-object -o OverflowSelfTests.o \
      ''${selftests[@]}
    suite_objects=()
    for name in ''${plugins[@]}; do
      dir=plugins/$name
      [ -d "$dir" ] || dir=external/$name
      files=( $(find "$dir" -name '*.swift' | sort) )
      if [ ''${#files[@]} -eq 0 ]; then
        echo "plugin $name has no Swift file under $dir"
        exit 1
      fi
      product=( $(grep -L 'PluginSelfTests' "''${files[@]}" || true) )
      if [ ''${#product[@]} -eq 0 ]; then
        echo "plugin $name has no Swift file outside its self-tests"
        exit 1
      fi
      swiftc -O -wmo -parse-as-library -module-name "$name" -I modules/api \
        -emit-module -emit-module-path "modules/plugins/$name.swiftmodule" \
        -emit-object -o "$name.o" \
        ${frameworks} \
        ''${product[@]}
      suites=( $(grep -l 'PluginSelfTests' "''${files[@]}" || true) )
      if [ ''${#suites[@]} -gt 0 ]; then
        swiftc -O -wmo -parse-as-library -module-name "$name" -I modules/api \
          -emit-module -emit-module-path "modules/suites/$name.swiftmodule" \
          -emit-object -o "$name-tests.o" \
          ${frameworks} \
          ''${files[@]}
        suite_objects+=( "$name-tests.o" )
      fi
    done
    plugin_objects=( ''${plugins[@]/%/.o} )
    swiftc -O -module-name OverflowCLI -I modules/api -I modules/plugins \
      Sources/CLI/main.swift Sources/CLI/InstalledPlugins.swift OverflowKit.o ''${plugin_objects[@]} \
      -framework Cocoa \
      -framework CoreVideo \
      -framework ScreenCaptureKit \
      -framework AudioToolbox \
      -framework IOKit \
      ${frameworks} \
      -o mac-overflow-overview
    swiftc -O -module-name OverflowDiagnostics -I modules/api -I modules/suites \
      tests/DiagnosticsMain.swift tests/Bench.swift tests/BenchScan.swift tests/InstalledPluginSuites.swift \
      OverflowKit.o OverflowSelfTests.o ''${suite_objects[@]} \
      -framework Cocoa \
      -framework CoreVideo \
      -framework ScreenCaptureKit \
      -framework AudioToolbox \
      -framework IOKit \
      ${frameworks} \
      -o overflow-diagnostics
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    python3 embed-svg.py --check
    python3 tools/layer-gate.py
    python3 tools/readme-tables.py --check
    python3 tools/readme-tables.py --self-test
    python3 tools/nix-settings.py --check --schema "$settingsSchema"
    python3 tools/apple-api.py --check
    python3 tools/apple-api.py --self-test
    python3 tools/layout.py --self-test
    mkdir -p api-probe
    cp -R tools api-probe/tools
    cp -R Sources api-probe/Sources
    cp -R plugins api-probe/plugins
    grep -v '^kAXWindowCreatedNotification' api-probe/tools/apple-api-dispositions.tsv > api-probe-dispositions.tsv
    mv api-probe-dispositions.tsv api-probe/tools/apple-api-dispositions.tsv
    if python3 tools/apple-api.py --root api-probe --check > api-probe.log 2>&1; then
      echo "apple-api gate accepted a constant without a disposition"
      exit 1
    fi
    grep -q "no disposition for kAXWindowCreatedNotification" api-probe.log
    mkdir -p gate-probe
    cp -R Sources gate-probe/Sources
    cp -R plugins gate-probe/plugins
    cp Package.swift gate-probe/Package.swift
    printf 'enum GateProbe { static func uses(_ engine: Engine) -> Bool { true } }\n' > gate-probe/Sources/OverflowKit/Model/GateProbe.swift
    printf 'enum PluginProbe { static func uses(_ feature: CapsOverlay.Feature?) -> Bool { feature != nil } }\n' > gate-probe/Sources/OverflowKit/Model/PluginProbe.swift
    printf 'enum CrossProbe { static func uses(_ feature: CapsOverlay.Feature?) -> Bool { feature != nil } }\n' > gate-probe/plugins/Wallpaper/CrossProbe.swift
    if python3 tools/layer-gate.py --root gate-probe --text-only --baseline tools/layer-baseline.tsv > gate-probe.log; then
      echo "layer gate accepted a file in Model/ that names Engine, a file in Model/ that names a plugin, or a plugin that names a plugin"
      exit 1
    fi
    grep -q "Model uses Engine: 1, NEW" gate-probe.log
    grep -q "Model uses CapsOverlay: 1, NEW" gate-probe.log
    grep -q "plugin Wallpaper uses plugin CapsOverlay: 1" gate-probe.log
    target=$(swiftc -print-target-info | python3 -c 'import json, sys; print(json.load(sys.stdin)["target"]["triple"])')
    sdk=$(xcrun --show-sdk-path)
    mkdir -p boundary-probe
    printf 'import OverflowKit\nfunc probe(_ engine: Engine) {}\n' > boundary-probe/EngineProbe.swift
    printf 'import OverflowKit\nfunc probe(_ main: DaemonMain) {}\n' > boundary-probe/DaemonMainProbe.swift
    printf 'import CapsOverlay\n' > boundary-probe/CapsOverlayProbe.swift
    printf 'import Foundation\nimport OverflowKit\nfunc probe(_ observers: Observers) { observers.send() }\n' > boundary-probe/SendProbe.swift
    printf 'import OverflowKit\nfunc probe(_ style: BarStyle) {}\n' > boundary-probe/BarStyleProbe.swift
    while read -r probe want; do
      log="boundary-probe/$probe.log"
      if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" -I modules/api "boundary-probe/$probe""Probe.swift" < /dev/null > "$log" 2>&1; then
        echo "probe $probe compiled against modules/api alone"
        exit 1
      fi
      if ! grep -qF "$want" "$log"; then
        echo "probe $probe refused for another reason; its log lacks: $want"
        cat "$log"
        exit 1
      fi
      echo "probe $probe refused: 1"
    done <<'PROBES'
Engine cannot find type 'Engine' in scope
DaemonMain cannot find type 'DaemonMain' in scope
CapsOverlay no such module 'CapsOverlay'
Send 'send' is inaccessible
BarStyle cannot find type 'BarStyle' in scope
PROBES
    mkdir -p fixture-probe
    swiftc -O -wmo -parse-as-library -module-name Fixture -I modules/api -emit-object -o fixture-probe/Fixture.o \
      tests/fixture-plugin/*.swift
    echo "fixture compiled as an external plugin against modules/api alone: 1"
    python3 tools/plugin-api.py --self-test
    python3 tools/plugin-api.py --check
    symbols() {
      local binary=$1 tool
      for tool in "xcrun nm" "llvm-nm" "nm"; do
        if $tool "$binary" > "$binary.symbols" 2>/dev/null && [ -s "$binary.symbols" ]; then
          return 0
        fi
      done
      echo "no nm in this build could read $binary"
      exit 1
    }
    symbols mac-overflow-overview
    symbols overflow-diagnostics
    if grep -q 'OverflowSelfTests' mac-overflow-overview.symbols; then
      echo "the installed binary links the self-test module"
      exit 1
    fi
    if ! grep -q 'OverflowSelfTests' overflow-diagnostics.symbols; then
      echo "the diagnostics binary does not link the self-test module"
      exit 1
    fi
    if [ ''${#plugins[@]} -gt 0 ] && ! grep -q '9selfTests' overflow-diagnostics.symbols; then
      echo "the diagnostics binary links no plugin suite"
      exit 1
    fi
    strings mac-overflow-overview > mac-overflow-overview.strings
    if [ ''${#plugins[@]} -eq 0 ] && grep -q 'BarController' mac-overflow-overview.strings; then
      echo "the plugin-free binary links the status-bar host"
      exit 1
    fi
    if [ ''${#plugins[@]} -gt 0 ] && ! grep -q 'BarController' mac-overflow-overview.strings; then
      echo "the binary with plugins does not link the status-bar host"
      exit 1
    fi
    if [ ''${#plugins[@]} -eq 0 ]; then
      status=0
      ./mac-overflow-overview bar > bar-probe.log 2>&1 || status=$?
      if [ "$status" != 2 ] || ! grep -q 'unknown command: bar' bar-probe.log \
        || ! grep -qF 'usage: mac-overflow-overview [--config PATH] [daemon | <command> ...]' bar-probe.log; then
        echo "the plugin-free binary does not refuse bar as an unknown command under a usage that names no bar"
        cat bar-probe.log
        exit 1
      fi
      echo "the plugin-free binary has no status-bar host: 1"
    fi
    ./overflow-diagnostics --self-test
    swiftc -O tests/RuntimeLatencyMonitor.swift -framework CoreGraphics -o runtime-latency-monitor
    ./runtime-latency-monitor --self-test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm555 mac-overflow-overview $out/bin/mac-overflow-overview
    plugins=( ${escapeShellArgs selected} )
    for name in ''${plugins[@]}; do
      dir=plugins/$name
      [ -d "$dir" ] || dir=external/$name
      if [ -d "$dir/integrations" ]; then
        mkdir -p "$out/share/mac-overflow-overview/$name"
        cp -R "$dir/integrations" "$out/share/mac-overflow-overview/$name/integrations"
      fi
    done
    runHook postInstall
  '';

  meta = {
    description = "Overflow-columns layout and workspace overview for macOS";
    mainProgram = "mac-overflow-overview";
    platforms = lib.platforms.darwin;
  };
})
