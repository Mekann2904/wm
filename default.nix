{ lib, callPackage, makeWrapper, runCommand
, plugins ? null
, pluginSources ? { }
, extraFrameworks ? [ ]
, settings ? null
}:
let
  build = callPackage ./wm-build.nix { inherit plugins pluginSources extraFrameworks; };
  toConfigText = (callPackage ./wm-config.nix { }).toConfigText;
  program = "wm";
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
      if [ -d "$bare/share/wm" ]; then
        for entry in "$bare/share/wm"/*; do
          name="$(basename "$entry")"
          [ -e "$out/share/wm/$name" ] || {
            echo "share/wm/$name is missing from the wrapper output"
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
      # The configuration's report without a plugin running, at build time: a settings
      # set that names a section no linked plugin claims, or a bind to a command this
      # build does not have, does not build.
      "$out/bin/${program}" check-config
    ''
