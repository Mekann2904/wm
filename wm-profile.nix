# The profile: one value, one package. `mkProfile` takes what a deployment passes and
# returns the package it installs with the checks it requires, each built once from
# these arguments:
#   package            what a deployment installs: the build output, or with `settings`
#                      an output that carries config.toml and starts `wm --config` with it;
#                      its passthru holds `bare` and `config` and nothing that reaches back
#   bare               the compiled build output, one derivation for every settings
#   config             the store file settings render to, or null without settings
#   checks.deployment  the package itself
#   checks.matrix      the fixed comparison of the plugin-free, the default and the
#                      fixture-plugin cells; a profile's arguments do not reach it
#   cells              those three cells as profiles
# Nothing in a derivation's passthru points back at the profile: nix compares two
# equal derivations attribute by attribute, and a cycle would never end.
# The jobs stay apart: fetch (wm-build.nix's src), compile (bare), render (config),
# wrap (package), compare (matrix). A bad argument stops the evaluation with the
# argument's name; nothing waits for a build.
#   nix-instantiate --eval --json -E 'let pkgs = import <nixpkgs> {}; in
#     ((pkgs.callPackage ./wm-profile.nix { }).mkProfile { }).package.drvPath'
# lib.nix and default.nix are the two ways a consumer calls it.
{ lib, callPackage, stdenv, makeWrapper, runCommand, swift, apple-sdk_14 }:
let
  arguments = import ./wm-arguments.nix { inherit lib; };
  renderer = callPackage ./wm-config.nix { };
  program = "wm";
  configFile = "share/${program}/config.toml";
in
rec {
  mkProfile =
    { plugins ? null
    , pluginSources ? { }
    , extraFrameworks ? [ ]
    , settings ? null
    }:
    let
      checked = arguments.check { inherit plugins pluginSources extraFrameworks settings; };
      bare = callPackage ./wm-build.nix {
        inherit plugins;
        pluginSources = checked.sources;
        extraFrameworks = checked.frameworks;
      };
      config =
        if settings == null then null
        else runCommand "${program}-config.toml"
          {
            text = renderer.toConfigText checked.settings;
            preferLocalBuild = true;
            meta.description = "The configuration of wm as TOML, rendered from nix";
          }
          ''printf '%s' "$text" > "$out"'';
      profile = rec {
        package =
          if config == null then bare // { passthru = { inherit bare config; }; }
          else runCommand "${program}-config"
            {
              nativeBuildInputs = [ makeWrapper ];
              bare = bare;
              config = config;
              passthru = { inherit bare config; };
              meta = {
                description = "${program} with its configuration rendered from nix";
                inherit (bare.meta) mainProgram platforms;
              };
            }
            ''
              [ -x "$bare/bin/${program}" ] || {
                echo "the build output has no bin/${program} to wrap"
                exit 1
              }
              mkdir -p "$out/bin" "$out/$(dirname "${configFile}")"
              cp "$config" "$out/${configFile}"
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
                  makeWrapper "$file" "$out/bin/${program}" --set-default WM_CONFIG "$out/${configFile}"
                else
                  ln -s "$file" "$out/bin/$name"
                fi
              done
              # The configuration's report without a plugin running, at build time: a settings
              # set that names a section no linked plugin claims, or a bind to a command this
              # build does not have, does not build.
              "$out/bin/${program}" check-config
              # The wrapper supplies this file as the default. An explicit --config at the
              # front wins; a --config after the command, a second one, or one without a path
              # is refused with the usage and 2.
              status=0
              "$out/bin/${program}" --config /no/such/config.toml check-config > late-probe.log 2>&1 || status=$?
              if [ "$status" != 1 ] || ! grep -q 'there is no file at /no/such/config.toml' late-probe.log; then
                echo "an explicit --config does not win over the package's configuration"
                cat late-probe.log
                exit 1
              fi
              for line in "check-config --config /no/such/config.toml" \
                          "--config /no/such/config.toml --config /no/such/config.toml check-config"; do
                status=0
                "$out/bin/${program}" $line > late-probe.log 2>&1 || status=$?
                if [ "$status" != 2 ]; then
                  echo "wm $line is not refused with 2"
                  cat late-probe.log
                  exit 1
                fi
              done
              printf '[plugin.nobody]\nwidth = 3\n' > negative.toml
              status=0
              "$out/bin/${program}" --config "$PWD/negative.toml" check-config > late-probe.log 2>&1 || status=$?
              if [ "$status" != 1 ] || ! grep -qF 'section [plugin.nobody] belongs to no installed plugin' late-probe.log; then
                echo "a configuration with an issue passes check-config through the wrapper"
                cat late-probe.log
                exit 1
              fi
            '';
        cells = {
          minimal = mkProfile { plugins = [ ]; };
          default = mkProfile { };
          fixture = mkProfile { plugins = [ "Fixture" ]; pluginSources.Fixture = ./tests/fixture-plugin; };
        };
        checks = {
          deployment = package;
          matrix = stdenv.mkDerivation {
            name = "wm-verification-matrix";
            unpackPhase = ":";
            nativeBuildInputs = [ swift ];
            buildInputs = [ apple-sdk_14 ];
            bare = cells.minimal.package;
            full = cells.default.package;
            external = cells.fixture.package;
            # The cells as packages: the matrix's own inputs, without a way back to a profile.
            passthru.cells = {
              minimal = cells.minimal.package;
              default = cells.default.package;
              fixture = cells.fixture.package;
            };
            installPhase = ''
              bash ${./tests/nix-minimal-core.sh} "$bare" "$full" "$external" > "$out"
            '';
          };
        };
        inherit bare config;
        plugins = checked.selected;
        src = bare.src;
      };
    in
    profile;
}
