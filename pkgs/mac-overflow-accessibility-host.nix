{
  lib,
  stdenv,
  apple-sdk_14,
}:
stdenv.mkDerivation {
  pname = "mac-overflow-accessibility-host";
  version = "1.1.0";
  src = ./mac-overflow-accessibility-host;

  buildInputs = [ apple-sdk_14 ];

  buildPhase = ''
    runHook preBuild
    $CC -O2 main.c -framework ApplicationServices -o mac-overflow-overview-host
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    app="$out/Applications/mac-overflow-overview-host.app"
    install -Dm555 mac-overflow-overview-host "$app/Contents/MacOS/mac-overflow-overview-host"
    cat > "$app/Contents/Info.plist" <<'EOF'
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>CFBundleIdentifier</key><string>com.mekann.mac-overflow-overview-host</string>
      <key>CFBundleName</key><string>mac-overflow-overview-host</string>
      <key>CFBundleExecutable</key><string>mac-overflow-overview-host</string>
      <key>CFBundlePackageType</key><string>APPL</string>
      <key>LSUIElement</key><true/>
    </dict></plist>
    EOF
    /usr/bin/codesign --force --sign - "$app"
    runHook postInstall
  '';

  meta = {
    description = "Stable Accessibility broker for mac-overflow-overview";
    platforms = lib.platforms.darwin;
  };
}
