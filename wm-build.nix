{
  lib,
  stdenv,
  swift,
  python3,
  git,
  apple-sdk_14,
  plugins ? null,
  pluginSources ? { },
  barHost ? null,
}:

let
  inherit (lib) concatStringsSep escapeShellArg escapeShellArgs mapAttrsToList;
  checked = (import ./wm-arguments.nix { inherit lib; }).check { inherit plugins pluginSources barHost; };
  external = checked.external;
  selected = checked.selected;
  sources = checked.sources;
  barEnabled = checked.barEnabled;
  # What a tool writes beside the sources is not input: a checkout that ran Python, an
  # editor's backup and the Finder's folder picture give the same src as a Git pin.
  junk = file:
    file.name == "__pycache__" || file.name == ".DS_Store"
    || lib.hasSuffix ".pyc" file.name || lib.hasSuffix ".pyo" file.name
    || lib.hasSuffix ".swp" file.name || lib.hasSuffix "~" file.name;
  # Under tests/ the build and its checks read Swift files and the fixture plugin alone. A
  # script or a Nix file there is run by whoever verifies, from the tree (wm-profile.nix names
  # nix-minimal-core.sh, flake.nix names the checks), never compiled: it is no input of the
  # binary, so the verdict's scripts and the flake's checks change no cell.
  # tools/nix-input-check.py holds it (its stage E). Under tools/ the source holds what the build
  # and its checks run and what those read, their tables and the siblings they load, by name.
  # A tool only a verifier runs from the tree (the cross-reference, the layer matrix, the gates'
  # own) is no input of the binary: the input check's stage F holds it.
  toolsOfTheBuild = [
    "apple-api-dispositions.tsv"
    "apple-api-private.tsv"
    "apple-api-sdk.tsv"
    "apple-api-undeclared.tsv"
    "apple-api.py"
    "boot-list.py"
    "boot-list.tsv"
    "config-usage.py"
    "contract-snapshot.py"
    "layer-baseline.tsv"
    "layer-gate.py"
    "layout.py"
    "machine-gate.py"
    "nix-input-check.py"
    "nix-profile-check.py"
    "nix-settings.py"
    "plugin-api.py"
    "plugin-api.tsv"
    "plugin-list.py"
    "plugin_manifest.py"
    "ports.tsv"
    "readme-tables.py"
    "target-gate.py"
    "targets.tsv"
  ];
  tracked = entry:
    if entry == "tools" then
      lib.fileset.unions (map (name: ./. + "/tools/${name}") toolsOfTheBuild)
    else if entry == "tests" then
      lib.fileset.unions [
        (lib.fileset.fileFilter (file: !junk file && lib.hasSuffix ".swift" file.name) ./tests)
        (lib.fileset.fileFilter (file: !junk file) ./tests/fixture-plugin)
      ]
    else
      lib.fileset.fileFilter (file: !junk file) (./. + "/${entry}");
  source = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions (map tracked [
      "Sources"
      "plugins"
      "tools"
      "tests"
      "README.md"
      "docs/development.md"
      "docs/files.md"
      "Package.swift"
      "embed-svg.py"
    ]);
  };
  settingsSchemaPath = ./wm-settings.nix;
  inTreeRows = ''
    python3 tools/plugin-list.py --check
    python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
    python3 tools/plugin-list.py --emit-suites > tests/InstalledPluginSuites.swift
    python3 tools/plugin-list.py --emit-optional-suites > Sources/WmSelfTests/OptionalSuites.swift
    # The in-tree modules are the rows of tools/targets.tsv, in dependency order; target-gate.py
    # holds the table to the targets of Package.swift. A row flagged public has its module emitted
    # into modules/public, the only directory a plugin's search path names; a row flagged kit is
    # linked into wm-diagnostics alone; a row flagged optional is linked only when a selected
    # plugin's files import it. A row whose when is bar is skipped, with its files, in a build
    # whose profile selects no bar; the kit's bar folder is skipped by name because the kit is
    # always.
    module_sources() {
      local file
      find "$1" -name '*.swift' | sort | while read -r file; do
        case "$file" in
          Sources/WmSelfTests/Bar/*) if [ "$WM_BAR" = 1 ]; then printf '%s\n' "$file"; fi ;;
          *) printf '%s\n' "$file" ;;
        esac
      done
    }
    # Every in-tree module compiles once, under the package name wm: a declaration marked package
    # is visible to these modules alone. A plugin compiles without the name and meets it as
    # inaccessible. No module is compiled for testing: the kit, the CLI and the tests import an
    # in-tree module plainly, and a declaration only they need is marked package. Each row's module
    # lands in modules/row/<name>, and a copy of a row flagged public in modules/public, the only
    # directory a plugin's search path names. A row compiles against the directories of its row's
    # depends alone: a file of a module that imports a module above it fails here as under SwiftPM.
    mkdir -p modules/row modules/public modules/plugins lists
    kit_objects=( )
    product_objects=( )
    optional=( )
    in_tree=( )
    cli_path=( )
    debug_rows=0
    while IFS=$'\t' read -r name path depends flags when; do
      if [ -z "$name" ] || [ "$name" = name ]; then continue; fi
      if [ -z "$flags" ] || [ -z "$when" ]; then
        echo "tools/targets.tsv: the row of $name has an empty flags or when field"
        exit 1
      fi
      if [ "$when" = bar ] && [ "$WM_BAR" != 1 ]; then continue; fi
      src=( $(module_sources "$path") )
      modules=modules/row/$name
      mkdir -p "$modules"
      row_path=( )
      for dep in $depends; do
        [ "$dep" = - ] || row_path+=( -I "modules/row/$dep" )
      done
      for entry in "''${row_path[@]}"; do printf '%s\n' "$entry"; done > "row-path-$name.txt"
      swiftc -O -wmo -parse-as-library -package-name wm -module-name "$name" ''${row_path[@]} \
        -emit-module -emit-module-path "$modules/$name.swiftmodule" -emit-object -o "$name.o" \
        "''${src[@]}" < /dev/null
      in_tree+=( -I "$modules" )
      case " $flags " in *' public '*) cp "$modules/$name.swiftmodule" modules/public/ ;; esac
      printf '%s\t%s\n' "$name" "$depends" >> rows-depends
      case " $flags " in
        *' kit '*) ;;
        *' optional '*) optional+=( "$name" ) ;;
        *) product_objects+=( "$name.o" ) ;;
      esac
      # The CLI's path is every built row but the kit's: the CLI names no suite helper.
      case " $flags " in *' kit '*) kit_objects+=( "$name.o" ) ;; *) cli_path+=( -I "$modules" ) ;; esac
      # No cell is built in debug. The gates check compiles each module with a DEBUG block once more with
      # DEBUG defined; the row's order is the file name's, so each meets the debug modules before it.
      if grep -qs '^[[:space:]]*#if DEBUG' ''${src[@]}; then
        debug_rows=$((debug_rows + 1))
        printf '%s\n' "''${src[@]}" > "$(printf 'debug-sources-%02d-%s.txt' "$debug_rows" "$name")"
      fi
    done < tools/targets.tsv
    # A plugin's product compiles against modules/public alone, where the rows a plugin may name
    # are. Its suite adds every row's directory, where the kit's module is, and modules/plugins,
    # where its product's module is. The paths are written down for the boundary probes.
    plugin_path=( -I modules/public )
    suite_path=( -I modules/public ''${in_tree[@]} -I modules/plugins )
    printf '%s\n' ''${plugin_path[@]} > core-path.txt
    printf '%s\n' ''${suite_path[@]} > suite-path.txt
    printf '%s\n' ''${cli_path[@]} > cli-path.txt
  '';
  staticChecks = ''
    python3 embed-svg.py --check
    python3 tools/layer-gate.py
    python3 tools/machine-gate.py --check
    python3 tools/machine-gate.py --self-test
    python3 tools/readme-tables.py --check
    python3 tools/readme-tables.py --self-test
    python3 tools/contract-snapshot.py --self-test
    python3 tools/nix-input-check.py --self-test
    python3 tools/nix-profile-check.py --self-test
    python3 tools/nix-settings.py --check --schema "$settingsSchema"
    python3 tools/apple-api.py --check
    python3 tools/apple-api.py --self-test
    python3 tools/layout.py --self-test
    python3 tools/plugin-list.py --self-test
    python3 tools/plugin_manifest.py --self-test
    python3 tools/target-gate.py --self-test
    python3 tools/target-gate.py --check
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
    mkdir -p gate-probe/tools
    cp tools/targets.tsv gate-probe/tools/targets.tsv
    printf 'enum GateProbe { static func uses(_ engine: Engine) -> Bool { true } }\n' > gate-probe/Sources/WmCore/Model/GateProbe.swift
    printf 'enum PluginProbe { static func uses(_ feature: Launcher.Feature?) -> Bool { feature != nil } }\n' > gate-probe/Sources/WmCore/Model/PluginProbe.swift
    printf 'enum CrossProbe { static func uses(_ feature: Launcher.Feature?) -> Bool { feature != nil } }\n' > gate-probe/plugins/Wallpaper/CrossProbe.swift
    if python3 tools/layer-gate.py --root gate-probe --text-only --baseline tools/layer-baseline.tsv > gate-probe.log; then
      echo "layer gate accepted a file in Model/ that names Engine, a file in Model/ that names a plugin, or a plugin that names a plugin"
      exit 1
    fi
    grep -q "Model uses WmKernel/Engine: 1, NEW" gate-probe.log || { echo "the gate probe's report lacks: Model uses WmKernel/Engine"; cat gate-probe.log; exit 1; }
    grep -q "Model uses Launcher: 1, NEW" gate-probe.log || { echo "the gate probe's report lacks: Model uses Launcher"; cat gate-probe.log; exit 1; }
    grep -q "plugin Wallpaper uses plugin Launcher: 1" gate-probe.log
    # A file behind the platform port that reads the machine itself is refused.
    printf '\nenum MachineProbe { static let all = MonitorInfo.all() }\n' >> gate-probe/Sources/WmKernel/Engine/Engine.swift
    cp tools/ports.tsv gate-probe/tools/ports.tsv
    if python3 tools/machine-gate.py --root gate-probe --check > machine-probe.log 2>&1; then
      echo "machine gate accepted a machine read in WmKernel/Engine/"
      exit 1
    fi
    grep -qF "MonitorInfo\\.all\\( is PlatformPort.monitors's to answer" machine-probe.log
    echo "machine gate refused a machine read behind the platform port: 1"
    target=$(swiftc -print-target-info | python3 -c 'import json, sys; print(json.load(sys.stdin)["target"]["triple"])')
    sdk=$(xcrun --show-sdk-path)
    mkdir -p boundary-probe
    mapfile -t core_path < core-path.txt
    mapfile -t suite_path < suite-path.txt
    # A plugin's search path, as the build wrote it down. A testing import of WmCore is refused
    # there and a plain one compiles, so the path names modules/public alone.
    printf '@testable import WmCore\nfunc probe(_ workspace: Workspace) {}\n' > boundary-probe/TestableImportProbe.swift
    if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${core_path[@]} boundary-probe/TestableImportProbe.swift < /dev/null > boundary-probe/TestableImport.log 2>&1; then
      echo "the search path of a plugin lets it import WmCore for testing"
      exit 1
    fi
    if ! grep -qF "module 'WmCore' was not compiled for testing" boundary-probe/TestableImport.log; then
      echo "the testing import was refused for another reason"
      cat boundary-probe/TestableImport.log
      exit 1
    fi
    # No in-tree module is compiled for testing. A suite's path names the kernel and the kit too,
    # and a testing import of either is refused there as the plugin's was on its own path.
    for module in WmKernel WmDarwin WmRuntime WmSelfTests; do
      printf '@testable import %s\n' "$module" > "boundary-probe/SuiteTestable$module.swift"
      if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${suite_path[@]} "boundary-probe/SuiteTestable$module.swift" < /dev/null > "boundary-probe/SuiteTestable$module.log" 2>&1; then
        echo "the search path of a suite lets it import $module for testing"
        exit 1
      fi
      if ! grep -qF "module '$module' was not compiled for testing" "boundary-probe/SuiteTestable$module.log"; then
        echo "the testing import of $module was refused for another reason"
        cat "boundary-probe/SuiteTestable$module.log"
        exit 1
      fi
      echo "probe SuiteTestable$module refused: 1"
    done
    # Each in-tree row compiled against its row's depends alone, as the build wrote the path down.
    # A file of a row that imports a built module the row does not depend on is refused there, and
    # the CLI's path names no kit.
    cut -f1 rows-depends > rows-built
    mapfile -t built < rows-built
    refused=0
    while IFS=$'\t' read -r name depends; do
      mapfile -t row_path < "row-path-$name.txt"
      for other in "''${built[@]}"; do
        [ "$other" != "$name" ] || continue
        case " $depends " in *" $other "*) continue ;; esac
        printf 'import %s\n' "$other" > boundary-probe/RowProbe.swift
        if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${row_path[@]} boundary-probe/RowProbe.swift < /dev/null > boundary-probe/RowProbe.log 2>&1; then
          echo "the search path of row $name lets a file of it import $other"
          exit 1
        fi
        grep -qF "no such module '$other'" boundary-probe/RowProbe.log || { echo "import $other from row $name was refused for another reason"; cat boundary-probe/RowProbe.log; exit 1; }
        refused=$((refused + 1))
      done
    done < rows-depends
    echo "probe RowPaths refused: $refused"
    mapfile -t cli_path < cli-path.txt
    printf 'import WmSelfTests\n' > boundary-probe/CliProbe.swift
    if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${cli_path[@]} boundary-probe/CliProbe.swift < /dev/null > boundary-probe/CliProbe.log 2>&1; then
      echo "the search path of the CLI lets it import the kit"
      exit 1
    fi
    grep -qF "no such module 'WmSelfTests'" boundary-probe/CliProbe.log || { echo "the kit was refused on the CLI's path for another reason"; cat boundary-probe/CliProbe.log; exit 1; }
    echo "probe CliPath refused: 1"
    # The DEBUG blocks of an in-tree module, compiled as a debug build compiles them: on an in-tree
    # path, under the package name, with DEBUG defined, each module emitted into modules/debug after the
    # debug modules of the rows before it. The kit's debug-only checks name declarations the kernel
    # declares under DEBUG alone, and names only @testable used to open fail here.
    mkdir -p modules/debug
    for list in debug-sources-*.txt; do
      [ -e "$list" ] || continue
      mapfile -t sources < "$list"
      module=''${list#debug-sources-*-}
      module=''${module%.txt}
      mapfile -t row_path < "row-path-$module.txt"
      if ! swiftc -emit-module -parse-as-library -D DEBUG -package-name wm -module-name "$module" \
          -sdk "$sdk" -target "$target" -I modules/debug ''${row_path[@]} \
          -emit-module-path "modules/debug/$module.swiftmodule" ''${sources[@]} < /dev/null > "boundary-probe/Debug$module.log" 2>&1; then
        echo "$module does not compile with DEBUG defined"
        cat "boundary-probe/Debug$module.log"
        exit 1
      fi
      echo "$module with DEBUG defined: compiles"
    done
    printf 'import WmCore\nfunc probe(_ workspace: Workspace) -> Int { workspace.id }\n' > boundary-probe/ImportProbe.swift
    swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${core_path[@]} boundary-probe/ImportProbe.swift < /dev/null
    printf 'import WmCore\nfunc probe(_ engine: Engine) {}\n' > boundary-probe/EngineProbe.swift
    printf 'import WmCore\nfunc probe(_ main: DaemonMain) {}\n' > boundary-probe/DaemonMainProbe.swift
    printf 'import Launcher\n' > boundary-probe/LauncherProbe.swift
    printf 'import WmSelfTests\n' > boundary-probe/KitProbe.swift
    printf 'import WmKernel\n' > boundary-probe/KernelProbe.swift
    printf 'import WmRuntime\n' > boundary-probe/RuntimeProbe.swift
    printf 'import WmDarwin\n' > boundary-probe/DarwinProbe.swift
    printf 'import WmBarHost\n' > boundary-probe/BarHostProbe.swift
    printf 'import WmCore\nfunc probe() -> Bool { SingleInstance.becomePrimaryIfFree(lockPath: "/tmp/probe.lock") }\n' > boundary-probe/SingleInstanceProbe.swift
    # A declaration marked package is for the in-tree modules, which compile under the package
    # name; a plugin compiles without it and finds the declaration inaccessible.
    printf 'import WmCore\nfunc probe() -> String { Trace.ms(0, 0) }\n' > boundary-probe/PackageFuncProbe.swift
    printf 'import WmCore\nfunc probe(_ id: WindowId) -> CGWindowSnapshot { CGWindowSnapshot(id: id, pid: 1, layer: 0, ownerName: nil, bounds: nil, onScreen: false) }\n' > boundary-probe/PackageInitProbe.swift
    printf 'import Foundation\nimport WmCore\nfunc probe(_ observers: Observers) { observers.send() }\n' > boundary-probe/SendProbe.swift
    # A declaration the kit needed is the in-tree modules': it is package, and a plugin cannot name it.
    printf 'import WmCore\nfunc probe() -> Trace.Destination { Trace.Destination(directory: "/tmp") }\n' > boundary-probe/KitOpenProbe.swift
    printf 'import WmCore\nfunc probe(_ style: BarStyle) {}\n' > boundary-probe/BarStyleProbe.swift
    # A plugin reads the kernel's model and changes it through the host's operations. Every write
    # form a second module has is refused by access control, each under the message named below.
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ m: MonitorId) { host.workspaces(for: m).first?.overlayRetreat = true }\n' > boundary-probe/OverlayRetreatProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ id: WindowId) { host.records[id]?.writeFailures = 0 }\n' > boundary-probe/WriteFailuresProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ id: WindowId) { host.records[id]?.frame.x = 0 }\n' > boundary-probe/RecordFrameProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ m: MonitorId, _ id: WindowId) { host.workspaces(for: m).first?.floating[id] = Box() }\n' > boundary-probe/FloatingProbe.swift
    printf 'import WmCore\nfunc probe(_ ws: Workspace, _ f: (inout WorkspaceState) -> Void) { f(&ws.state) }\n' > boundary-probe/StateInoutProbe.swift
    # A plugin writes a frame through the OwnedWindow its claim answered, and constructs none
    # itself: the host has no frame writer of its own left.
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ id: WindowId) { host.applyFrame(id, Box(), on: nil, forceSize: false) }\n' > boundary-probe/HostApplyFrameProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ id: WindowId, _ m: MonitorId) { _ = host.dispatchFrame(id, Box(), on: m, forceSize: false) }\n' > boundary-probe/HostDispatchFrameProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ id: WindowId) { host.raise([id]) }\n' > boundary-probe/HostRaiseProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ record: WindowRecord, _ m: MonitorInfo) { _ = host.parkFrame(for: record, monitor: m, corner: nil) }\n' > boundary-probe/HostParkForProbe.swift
    printf 'import WmCore\nfunc probe(_ host: any PluginHost, _ record: WindowRecord) { host.detachOwnedWindow(record) }\n' > boundary-probe/HostDetachProbe.swift
    printf 'import WmCore\nfunc probe(_ id: WindowId) { _ = OwnedWindow(id: id) }\n' > boundary-probe/OwnedInitProbe.swift
    printf 'import WmCore\nfunc probe(_ window: OwnedWindow, _ m: MonitorInfo) { _ = window.applyFrame(Box(), on: nil, forceSize: false); _ = window.parkFrame(monitor: m); _ = window.detach() }\n' > boundary-probe/OwnedUseProbe.swift
    swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${core_path[@]} boundary-probe/OwnedUseProbe.swift < /dev/null
    while read -r probe want; do
      log="boundary-probe/$probe.log"
      if swiftc -typecheck -parse-as-library -sdk "$sdk" -target "$target" ''${core_path[@]} "boundary-probe/$probe""Probe.swift" < /dev/null > "$log" 2>&1; then
        echo "probe $probe compiled on the search path of a plugin"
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
Launcher no such module 'Launcher'
Kit no such module 'WmSelfTests'
Kernel no such module 'WmKernel'
Runtime no such module 'WmRuntime'
Darwin no such module 'WmDarwin'
BarHost no such module 'WmBarHost'
SingleInstance cannot find 'SingleInstance' in scope
PackageFunc 'ms' is inaccessible due to 'package' protection level
PackageInit initializer is inaccessible due to 'package' protection level
KitOpen 'Destination' is inaccessible due to 'package' protection level
Send 'send' is inaccessible
OverlayRetreat cannot assign to property: 'overlayRetreat' setter is inaccessible
WriteFailures cannot assign to property: 'writeFailures' setter is inaccessible
RecordFrame cannot assign to property: 'frame' setter is inaccessible
Floating cannot assign through subscript: 'floating' setter is inaccessible
StateInout cannot pass immutable value as inout argument: 'state' setter is inaccessible
HostApplyFrame value of type 'any PluginHost' has no member 'applyFrame'
HostDispatchFrame value of type 'any PluginHost' has no member 'dispatchFrame'
HostRaise value of type 'any PluginHost' has no member 'raise'
HostParkFor incorrect argument label in call (have 'for:monitor:corner:', expected 'windowSize:monitor:corner:')
HostDetach value of type 'any PluginHost' has no member 'detachOwnedWindow'
OwnedInit 'OwnedWindow' initializer is inaccessible due to 'package' protection level
BarStyle cannot find type 'BarStyle' in scope
PROBES
    mkdir -p fixture-probe
    python3 tools/plugin_manifest.py --lists tests/fixture-plugin lists/fixture
    mapfile -t fixture_product < lists/fixture.product
    mapfile -t fixture_suite < lists/fixture.suite
    if [ ''${#fixture_suite[@]} -eq 0 ]; then
      echo "the fixture has no suite under tests/fixture-plugin/Tests"
      exit 1
    fi
    swiftc -O -wmo -enable-testing -parse-as-library -module-name Fixture ''${core_path[@]} \
      -emit-module -emit-module-path fixture-probe/Fixture.swiftmodule -emit-object -o fixture-probe/Fixture.o \
      "''${fixture_product[@]}"
    swiftc -O -wmo -parse-as-library -module-name FixtureTests ''${suite_path[@]} -I fixture-probe \
      -emit-object -o fixture-probe/FixtureTests.o \
      "''${fixture_suite[@]}"
    echo "fixture compiled as an external plugin and its suite against the module a plugin compiles with and the kit: 1"
    python3 tools/plugin-api.py --self-test
    python3 tools/plugin-api.py --check
    python3 tools/boot-list.py --self-test
    python3 tools/boot-list.py --check
    swiftc -O tests/RuntimeLatencyMonitor.swift -framework CoreGraphics -o runtime-latency-monitor
    ./runtime-latency-monitor --self-test
  '';
  gates = stdenv.mkDerivation {
    pname = "wm-gates";
    version = "0.1.0";
    src = source;
    nativeBuildInputs = [ swift python3 git ];
    buildInputs = [ apple-sdk_14 ];
    settingsSchema = settingsSchemaPath;
    NIX_CC_USE_RESPONSE_FILE = "0";
    doCheck = false;
    buildPhase = ''
      runHook preBuild
      export WM_BAR=1
      ${inTreeRows}
      ${staticChecks}
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      echo "static gates: PASS" > "$out/static-gates"
      runHook postInstall
    '';
    meta = {
      description = "The static gates and boundary probes of wm";
      platforms = lib.platforms.darwin;
    };
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "wm";
  version = "0.1.0";
  src = source;
  nativeBuildInputs = [ swift python3 git ];
  buildInputs = [ apple-sdk_14 ];
  settingsSchema = settingsSchemaPath;
  plugins = selected;
  # The wrapper hands swiftc its arguments as a response file that the driver reads from a process
  # substitution (`@/dev/fd/63`); once, in the judge of a75efd2, that read failed with a bad file
  # descriptor and took the build with it. No command line here comes near the argument limit, so
  # the wrapper passes the arguments plainly.
  NIX_CC_USE_RESPONSE_FILE = "0";

  buildPhase = ''
    runHook preBuild

    install -d external
    ${concatStringsSep "\n" (mapAttrsToList (name: source: "cp -R -L ${source} external/${name}") sources)}
    plugins=( ${escapeShellArgs selected} )
    export WM_PLUGINS="''${plugins[*]}"
    export WM_BAR=${if barEnabled then "1" else "0"}
    ${inTreeRows}
    # The CLI and the diagnostics binary use the in-tree modules and the objects they were emitted with.
    # A plugin's product and suite are two lists from one reader of its manifest, one path per
    # line in a file each: mapfile keeps a path with a space one path. The product is built with
    # testing enabled, so that its suite, the module <name>Tests, reaches the plugin's internals.
    # A framework a plugin imports is linked through its import; the core's are named below.
    suite_objects=()
    plugin_files=( )
    : > suite-names
    printf '%s\n' "''${plugins[@]}" > selected
    for name in ''${plugins[@]}; do
      dir=plugins/$name
      [ -d "$dir" ] || dir=external/$name
      python3 tools/plugin_manifest.py --lists "$dir" "lists/$name"
      mapfile -t product < "lists/$name.product"
      mapfile -t suite < "lists/$name.suite"
      plugin_files+=( "''${product[@]}" "''${suite[@]}" )
      if [ ''${#product[@]} -eq 0 ]; then
        echo "plugin $name has no Swift file outside $dir/Tests"
        exit 1
      fi
    done
    cat > compile-plugin.sh <<'PLUGIN'
#!/bin/bash
set -eu
name=$1
mapfile -t plugin_path < core-path.txt
mapfile -t suite_path < suite-path.txt
mapfile -t product < "lists/$name.product"
mapfile -t suite < "lists/$name.suite"
swiftc -O -wmo -enable-testing -parse-as-library -module-name "$name" "''${plugin_path[@]}" \
  -emit-module -emit-module-path "modules/plugins/$name.swiftmodule" \
  -emit-object -o "$name.o" \
  "''${product[@]}"
if [ "''${#suite[@]}" -gt 0 ]; then
  swiftc -O -wmo -parse-as-library -module-name "''${name}Tests" "''${suite_path[@]}" \
    -emit-module -emit-module-path "modules/plugins/''${name}Tests.swiftmodule" \
    -emit-object -o "$name-tests.o" \
    "''${suite[@]}"
fi
PLUGIN
    cores="''${NIX_BUILD_CORES:-1}"
    if [ -z "$cores" ] || [ "$cores" -lt 1 ] 2>/dev/null; then cores=1; fi
    if [ ''${#plugins[@]} -gt 0 ]; then
      printf '%s\n' "''${plugins[@]}" | xargs -P "$cores" -n 1 bash ./compile-plugin.sh
    fi
    for name in ''${plugins[@]}; do
      mapfile -t suite < "lists/$name.suite"
      if [ ''${#suite[@]} -gt 0 ]; then
        suite_objects+=( "$name-tests.o" )
        echo "$name" >> suite-names
      fi
    done
    plugin_objects=( ''${plugins[@]/%/.o} )
    # The CLI's files are its directory's, as Package.swift has the target: a file added
    # under Sources/CLI is compiled without a second list to keep.
    cli=( $(find Sources/CLI -name '*.swift' | sort) )
    # An optional row is linked by the plugins that import it, into both binaries, and by none other.
    used=( )
    for name in ''${optional[@]}; do
      if [ ''${#plugin_files[@]} -gt 0 ] && grep -qs "^import $name$" "''${plugin_files[@]}"; then used+=( "$name.o" ); fi
    done
    swiftc -O -package-name wm -module-name WmCLI ''${cli_path[@]} -I modules/plugins \
      ''${cli[@]} ''${product_objects[@]} ''${used[@]} ''${plugin_objects[@]} \
      -framework Cocoa \
      -framework CoreVideo \
      -framework ScreenCaptureKit \
      -framework AudioToolbox \
      -framework IOKit \
      -o wm
    swiftc -O -package-name wm -module-name WmDiagnostics ''${in_tree[@]} -I modules/plugins \
      tests/DiagnosticsMain.swift tests/Bench.swift tests/BenchScan.swift tests/BenchCapture.swift tests/BenchSync.swift tests/InstalledPluginSuites.swift \
      ''${product_objects[@]} ''${kit_objects[@]} ''${used[@]} ''${plugin_objects[@]} ''${suite_objects[@]} \
      -framework Cocoa \
      -framework CoreVideo \
      -framework ScreenCaptureKit \
      -framework AudioToolbox \
      -framework IOKit \
      -o wm-diagnostics
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    python3 embed-svg.py --check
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
    symbols wm
    symbols wm-diagnostics
    if grep -q 'WmSelfTests' wm.symbols; then
      echo "the installed binary links the self-test module"
      exit 1
    fi
    if ! grep -q 'WmSelfTests' wm-diagnostics.symbols; then
      echo "the diagnostics binary does not link the self-test module"
      exit 1
    fi
    while read -r name; do
      suite="''${name}Tests"
      if grep -q "''${#suite}''${suite}" wm.symbols; then
        echo "the installed binary links the suite of $name"
        exit 1
      fi
      if ! grep -q "''${#suite}''${suite}" wm-diagnostics.symbols; then
        echo "the diagnostics binary does not link the suite of $name"
        exit 1
      fi
    done < suite-names
    for name in $(ls plugins); do
      if ! grep -qxF "$name" selected && grep -q "[$]s''${#name}''${name}" wm.symbols; then
        echo "the installed binary links $name, which the selection does not name"
        exit 1
      fi
    done
    # The daemon hands the broker its answers before the first plugin starts.
    if ! grep -q 'PermissionHost.install()' Sources/WmRuntime/DaemonMain.swift; then
      echo "the daemon does not hand the broker its permission answers"
      exit 1
    fi
    strings wm > wm.strings
    # The host is linked by WM_BAR alone: a build without it (an empty selection, or barHost = false beside
    # any other) holds no host and has no bar command, whatever plugins it links.
    if [ "$WM_BAR" = 0 ] && grep -q 'BarController' wm.strings; then
      echo "a build without the status-bar host links it"
      exit 1
    fi
    if [ ''${#plugins[@]} -eq 0 ] && grep -q 'PanelController' wm.strings; then
      echo "the plugin-free binary links the side panel"
      exit 1
    fi
    if [ ''${#plugins[@]} -eq 0 ] && grep -q 'SidePanelButton' wm.strings; then
      echo "the plugin-free binary links the widget two plugins share"
      exit 1
    fi
    if [ "$WM_BAR" = 1 ] && ! grep -q 'BarController' wm.strings; then
      echo "a build with the status-bar host does not link it"
      exit 1
    fi
    # The host is linked and no selected plugin has a bar half: `wm bar` has nothing to show and exits at once,
    # before the lock, the configuration and NSApplication. The watchdog ends a bar that does not.
    if [ "$WM_BAR" = 1 ] && ! grep -q 'bar: [A-Z]' Sources/CLI/InstalledPlugins.swift; then
      ./wm bar > bar-idle.log 2>&1 &
      bar_pid=$!
      ( sleep 10; kill "$bar_pid" 2>/dev/null ) &
      watchdog_pid=$!
      status=0
      wait "$bar_pid" || status=$?
      kill "$watchdog_pid" 2>/dev/null || true
      wait "$watchdog_pid" 2>/dev/null || true
      if [ "$status" != 0 ] || ! grep -qF '[wm] bar: no linked plugin has a bar half; exiting' bar-idle.log; then
        echo "the binary with the status-bar host and no bar half does not exit at once (status $status)"
        cat bar-idle.log
        exit 1
      fi
      echo "the binary with the status-bar host and no bar half: wm bar exits 0 at once: 1"
    fi
    if [ "$WM_BAR" = 0 ]; then
      status=0
      ./wm bar > bar-probe.log 2>&1 || status=$?
      if [ "$status" != 2 ] || ! grep -q 'unknown command: bar' bar-probe.log \
        || ! grep -qF 'usage: wm [--config PATH] [daemon | check-config | <command> ...]' bar-probe.log; then
        echo "a build without the status-bar host does not refuse bar as an unknown command under a usage that names no bar"
        cat bar-probe.log
        exit 1
      fi
      if [ ''${#plugins[@]} -eq 0 ]; then
        echo "the plugin-free binary has no status-bar host: 1"
      else
        echo "the binary with plugins and barHost false has no status-bar host: 1"
      fi
    fi
    ./wm usage > usage-probe.log 2>&1
    if [ "$?" != 0 ] || ! head -n 1 usage-probe.log | grep -qF 'usage: wm [--config PATH]'; then
      echo "wm usage does not print the usage on stdout and exit 0"
      cat usage-probe.log
      exit 1
    fi
    probes=("status extra|status takes no argument" "no-such-command|unknown command: no-such-command")
    case " ''${plugins[*]} " in
      *" Panel "*) probes+=("panel on off|panel takes one argument") ;;
      *) probes+=("panel on off|unknown command: panel on off") ;;
    esac
    for probe in "''${probes[@]}"; do
      arguments=''${probe%%|*}
      expected=''${probe#*|}
      status=0
      ./wm $arguments > command-probe.log 2>&1 || status=$?
      if [ "$status" != 2 ] || ! grep -qF "$expected" command-probe.log; then
        echo "wm $arguments is not refused with 2 and: $expected"
        cat command-probe.log
        exit 1
      fi
    done
    printf '[plugin.nobody]\nwidth = 3\n' > check-config-probe.toml
    status=0
    ./wm --config check-config-probe.toml check-config > check-config-probe.log 2>&1 || status=$?
    if [ "$status" != 1 ] || ! grep -qF 'section [plugin.nobody] belongs to no installed plugin' check-config-probe.log; then
      echo "wm check-config does not report a section no installed plugin claims"
      cat check-config-probe.log
      exit 1
    fi
    : > check-config-clean.toml
    if ! ./wm --config check-config-clean.toml check-config > check-config-clean.log 2>&1; then
      echo "wm check-config refuses an empty configuration"
      cat check-config-clean.log
      exit 1
    fi
    if ./wm --config "$PWD/no-such-config.toml" check-config > check-config-missing.log 2>&1; then
      echo "wm check-config accepts a missing file"
      exit 1
    fi
    # One probe per linked plugin: a `case` runs its first matching arm only, so a build that
    # links two plugins with probes would run one plugin's probes and skip the other's.
    linked() { case " ''${plugins[*]} " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
    if linked Wallpaper; then
      printf '[binds]\ncmd+w = "wallpaper:toggle"\n' > check-config-plugin-bind.toml
      if ./wm --config check-config-plugin-bind.toml check-config > check-config-plugin-bind.log 2>&1; then
        echo "wm check-config knows the plugin commands of this build: 1"
      else
        echo "wm check-config does not know a plugin command of this build"
        cat check-config-plugin-bind.log
        exit 1
      fi
    fi
    if linked Panel; then
      printf '[panel]\nwidth = 420\n\n[panel.app.1]\nowner-name = "kitty"\n' > check-config-alias.toml
      if ./wm --config check-config-alias.toml check-config > check-config-alias.log 2>&1; then
        echo "wm check-config reads a plugin's section under its alias while the plugin is linked: 1"
      else
        echo "wm check-config reports a plugin's section written under its alias"
        cat check-config-alias.log
        exit 1
      fi
      printf '[panel]\nwidth = 420\n\n[plugin.panel]\nwidth = 300\n' > check-config-alias-twice.toml
      status=0
      ./wm --config check-config-alias-twice.toml check-config > check-config-alias-twice.log 2>&1 || status=$?
      if [ "$status" != 1 ] || ! grep -qF 'section [panel] is another name of [plugin.panel]; the file names both' check-config-alias-twice.log; then
        echo "wm check-config does not report a plugin's section that the file names both ways"
        cat check-config-alias-twice.log
        exit 1
      fi
      echo "wm check-config reports a section the file names both ways, once: 1"
    fi
    if [ ''${#plugins[@]} -gt 0 ]; then
      first="$(grep -o 'name: "[a-z0-9-]*"' Sources/CLI/InstalledPlugins.swift | head -1 | cut -d'"' -f2)"
      printf '[plugin.%s]\nunread = 1\n' "$first" > check-config-keys.toml
      if ./wm --config check-config-keys.toml check-config > check-config-keys.log 2>&1; then
        echo "wm check-config leaves the keys of a claimed section to the running plugin: $first"
      else
        echo "wm check-config judges the keys of a claimed section"
        cat check-config-keys.log
        exit 1
      fi
      printf '[plugin.%s.table.1]\nkey = 1\n' "$first" > check-config-table.toml
      if ./wm --config check-config-table.toml check-config > check-config-table.log 2>&1; then
        echo "wm check-config counts a table under a plugin's section as that plugin's: $first"
      else
        echo "wm check-config reports a table under an installed plugin's section"
        cat check-config-table.log
        exit 1
      fi
    fi
    echo "wm check-config reports an unclaimed section and a missing file, and accepts an empty configuration: 1"
    ./wm-diagnostics --self-test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm555 wm $out/bin/wm
    plugins=( ${escapeShellArgs selected} )
    for name in ''${plugins[@]}; do
      dir=plugins/$name
      [ -d "$dir" ] || dir=external/$name
      if [ -d "$dir/integrations" ]; then
        mkdir -p "$out/share/wm/$name"
        cp -R "$dir/integrations" "$out/share/wm/$name/integrations"
      fi
    done
    runHook postInstall
  '';

  meta = {
    description = "Overflow-columns layout and workspace overview for macOS";
    mainProgram = "wm";
    platforms = lib.platforms.darwin;
  };
  # What the build was asked for, for whoever installs it: a Home Manager module starts the bar job
  # of a selection with a bar half, and not of one without. passthru is no input of the derivation.
  passthru.selection = {
    plugins = selected;
    inherit barEnabled;
    barHalves = checked.barHalves;
    barUnread = checked.barUnread;
  };
  passthru.gates = gates;
})
