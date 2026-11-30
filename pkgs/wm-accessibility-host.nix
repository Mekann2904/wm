{
  lib,
  stdenv,
  apple-sdk_14,
}:
stdenv.mkDerivation {
  pname = "wm-accessibility-host";
  version = "1.1.0";
  src = ./wm-accessibility-host;

  buildInputs = [ apple-sdk_14 ];

  buildPhase = ''
    runHook preBuild
    $CC -O2 main.c -framework ApplicationServices -o wm-accessibility-host
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    app="$out/Applications/wm-accessibility-host.app"
    install -Dm555 wm-accessibility-host "$app/Contents/MacOS/wm-accessibility-host"
    cat > "$app/Contents/Info.plist" <<'EOF'
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>CFBundleIdentifier</key><string>com.mekann.wm-accessibility-host</string>
      <key>CFBundleName</key><string>wm-accessibility-host</string>
      <key>CFBundleExecutable</key><string>wm-accessibility-host</string>
      <key>CFBundlePackageType</key><string>APPL</string>
      <key>LSUIElement</key><true/>
    </dict></plist>
    EOF
    /usr/bin/codesign --force --sign - "$app"
    runHook postInstall
  '';

  meta = {
    description = "Stable Accessibility broker for wm";
    platforms = lib.platforms.darwin;
  };
}
