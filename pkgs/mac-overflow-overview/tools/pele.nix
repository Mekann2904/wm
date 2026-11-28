{ lib, stdenvNoCC, fetchurl, nodejs, makeWrapper }:

stdenvNoCC.mkDerivation {
  pname = "pele-render";
  version = "1.13.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/pele/-/pele-1.13.0.tgz";
    hash = "sha256-APh52Gxabs6JfvcOGP0iiplSu6M4oMsSk7NzkA10FL0=";
  };

  script = ./pele-render.mjs;

  nativeBuildInputs = [ makeWrapper ];
  phases = [ "installPhase" ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/node_modules/pele" "$out/bin"
    tar -xzf "$src" --strip-components=1 -C "$out/lib/node_modules/pele"
    cp "$script" "$out/lib/pele-render.mjs"
    makeWrapper "${lib.getExe nodejs}" "$out/bin/pele-render" \
      --add-flags "$out/lib/pele-render.mjs"
    runHook postInstall
  '';

  meta = {
    description = "Render one Mermaid diagram to SVG with Pele";
    platforms = nodejs.meta.platforms;
  };
}
