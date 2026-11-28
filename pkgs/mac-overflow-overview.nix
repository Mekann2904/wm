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
        if [ "$name" = share ]; then
          cp -R "$entry/." "$out/share/"
        elif [ "$name" != bin ]; then
          ln -s "$entry" "$out/$name"
        fi
      done
      if [ -d "$bare/share/mac-overflow-overview" ]; then
        for entry in "$bare/share/mac-overflow-overview"/*; do
          name="$(basename "$entry")"
          [ -e "$out/share/mac-overflow-overview/$name" ] || {
            echo "share/mac-overflow-overview/$name is missing from the wrapper output"
            exit 1
          }
        done
      fi
      for file in "$bare"/bin/*; do
        name="$(basename "$file")"
        if [ "$name" = "${program}" ]; then
          makeWrapper "$file" "$out/bin/${program}" --add-flags "--config $out/${configFile}"
        else
          ln -s "$file" "$out/bin/$name"
        fi
      done
    ''
