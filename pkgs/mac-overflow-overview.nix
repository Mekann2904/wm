{
  lib,
  stdenv,
  swift,
  python3,
  apple-sdk_14,
  plugins ? [ "PluginCapsOverlay" "PluginKittyTint" "PluginWallpaper" ],
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "mac-overflow-overview";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./mac-overflow-overview;
    fileset = lib.fileset.unions (map (entry: ./mac-overflow-overview + "/${entry}") [
      "Sources"
      "tools"
      "tests"
      "docs"
      "Assets"
      "README.md"
      "Package.swift"
      "embed-svg.py"
    ]);
  };

  nativeBuildInputs = [ swift python3 ];
  buildInputs = [ apple-sdk_14 ];

  buildPhase = ''
    runHook preBuild

    pi_svg="$(python3 embed-svg.py --recolor '#000=#fff' Assets/pi.svg | base64 | tr -d '\n')"
    codex_svg="$(python3 embed-svg.py --recolor 'currentColor=#fff' Assets/codex.svg | base64 | tr -d '\n')"
    cloudflare_svg="$(python3 embed-svg.py --recolor 'currentColor=#fff' Assets/cloudflare.svg | base64 | tr -d '\n')"
    google_svg="$(python3 embed-svg.py --recolor 'currentColor=#fff' Assets/google.svg | base64 | tr -d '\n')"
    cat > Sources/Bar/EmbeddedBarAssets.swift <<EOF
    import AppKit
    import Foundation

    enum BarAssets {
        private static func svg(_ encoded: String) -> NSImage? {
            guard let data = Data(base64Encoded: encoded),
                  let image = NSImage(data: data) else { return nil }
            image.isTemplate = false
            return image
        }

        static let piIcon = svg("$pi_svg")
        static let codexIcon = svg("$codex_svg")
        static let cloudflareIcon = svg("$cloudflare_svg")
        static let googleIcon = svg("$google_svg")
    }
    EOF

    plugins=( ${lib.escapeShellArgs plugins} )
    export OVERFLOW_PLUGINS="''${plugins[*]}"
    python3 tools/plugin-list.py --check
    python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
    kit=( $(find Sources -name '*.swift' | grep -v '^Sources/CLI/' | grep -v '^Sources/SelfTests/' | grep -v '^Sources/Plugin' | sort) )
    selftests=( $(find Sources/SelfTests -name '*.swift' | sort) )
    mkdir -p modules
    swiftc -O -wmo -enable-testing -parse-as-library -module-name OverflowKit \
      -emit-module -emit-module-path modules/OverflowKit.swiftmodule \
      -emit-object -o OverflowKit.o \
      ''${kit[@]}
    swiftc -O -wmo -enable-testing -parse-as-library -module-name OverflowSelfTests \
      -I modules \
      -emit-module -emit-module-path modules/OverflowSelfTests.swiftmodule \
      -emit-object -o OverflowSelfTests.o \
      ''${selftests[@]}
    for name in ''${plugins[@]}; do
      files=( $(find "Sources/$name" -name '*.swift' | sort) )
      if [ ''${#files[@]} -eq 0 ]; then
        echo "plugin $name has no Swift file under Sources/$name"
        exit 1
      fi
      swiftc -O -wmo -enable-testing -parse-as-library -module-name "$name" -I modules \
        -emit-module -emit-module-path "modules/$name.swiftmodule" \
        -emit-object -o "$name.o" \
        ''${files[@]}
    done
    plugin_objects=( ''${plugins[@]/%/.o} )
    swiftc -O -module-name OverflowCLI -I modules \
      Sources/CLI/main.swift Sources/CLI/InstalledPlugins.swift OverflowKit.o OverflowSelfTests.o ''${plugin_objects[@]} \
      -framework Cocoa \
      -framework CoreVideo \
      -framework ScreenCaptureKit \
      -framework AudioToolbox \
      -framework IOKit \
      -o mac-overflow-overview
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    python3 tools/layer-gate.py
    python3 tools/readme-tables.py --check
    python3 tools/readme-tables.py --self-test
    python3 tools/apple-api.py --check
    python3 tools/apple-api.py --self-test
    mkdir -p api-probe
    cp -R tools api-probe/tools
    cp -R Sources api-probe/Sources
    cp -R docs api-probe/docs
    cp README.md api-probe/README.md
    grep -v '^kAXWindowCreatedNotification' api-probe/tools/apple-api-dispositions.tsv > api-probe-dispositions.tsv
    mv api-probe-dispositions.tsv api-probe/tools/apple-api-dispositions.tsv
    if python3 tools/apple-api.py --root api-probe --check > api-probe.log 2>&1; then
      echo "apple-api gate accepted a constant without a disposition"
      exit 1
    fi
    grep -q "no disposition for kAXWindowCreatedNotification" api-probe.log
    mkdir -p gate-probe
    cp -R Sources gate-probe/Sources
    cp Package.swift gate-probe/Package.swift
    printf 'enum GateProbe { static func uses(_ engine: Engine) -> Bool { true } }\n' > gate-probe/Sources/Model/GateProbe.swift
    printf 'enum PluginProbe { static func uses(_ feature: PluginCapsOverlay.Feature?) -> Bool { feature != nil } }\n' > gate-probe/Sources/Model/PluginProbe.swift
    printf 'enum CrossProbe { static func uses(_ feature: PluginCapsOverlay.Feature?) -> Bool { feature != nil } }\n' > gate-probe/Sources/PluginWallpaper/CrossProbe.swift
    if python3 tools/layer-gate.py --root gate-probe --text-only --baseline tools/layer-baseline.tsv > gate-probe.log; then
      echo "layer gate accepted a file in Model/ that names Engine, a file in Model/ that names a plugin, or a plugin that names a plugin"
      exit 1
    fi
    grep -q "Model uses Engine: 1, NEW" gate-probe.log
    grep -q "Model uses PluginCapsOverlay: 1, NEW" gate-probe.log
    grep -q "plugin PluginWallpaper uses plugin PluginCapsOverlay: 1" gate-probe.log
    ./mac-overflow-overview --self-test
    swiftc -O tests/RuntimeLatencyMonitor.swift -framework CoreGraphics -o runtime-latency-monitor
    ./runtime-latency-monitor --self-test
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm555 mac-overflow-overview $out/bin/mac-overflow-overview
    runHook postInstall
  '';

  meta = {
    description = "Overflow-columns layout and workspace overview for macOS";
    mainProgram = "mac-overflow-overview";
    platforms = lib.platforms.darwin;
  };
})
