{ lib, callPackage, makeWrapper, runCommand
, plugins ? null
, pluginSources ? { }
, extraFrameworks ? [ ]
, settings ? null
}:
let
  build = callPackage ./mac-overflow-overview-build.nix { inherit plugins pluginSources extraFrameworks; };
  toConfigText = (callPackage ./mac-overflow-overview-config.nix { }).toConfigText;
  program = "mac-overflow-overview";
  configFile = "share/${program}/config.toml";
in
if settings == null then
  build
else
  runCommand "${program}-config"
    {
      nativeBuildInputs = [ makeWrapper ];
      bare = build;
      config = toConfigText settings;
      meta = {
        description = "${program} with its configuration rendered from nix";
        inherit (build.meta) mainProgram platforms;
      };
    }
    ''
      [ -x "$bare/bin/${program}" ] || {
        echo "the build output has no bin/${program} to wrap"
        exit 1
      }
      mkdir -p "$out/bin" "$out/$(dirname "${configFile}")"
      printf '%s' "$config" > "$out/${configFile}"
      for entry in "$bare"/*; do
        name="$(basename "$entry")"
        if [ "$name" != bin ]; then
          ln -s "$entry" "$out/$name"
        fi
      done
      for file in "$bare"/bin/*; do
        name="$(basename "$file")"
        if [ "$name" = "${program}" ]; then
          makeWrapper "$file" "$out/bin/${program}" --add-flags "--config $out/${configFile}"
        else
          ln -s "$file" "$out/bin/$name"
        fi
      done
    ''
