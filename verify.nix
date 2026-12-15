# The verification matrix: the package under each plugin selection, and the
# probe that compares the cells. A cell is green when nix builds it and its
# check phase passes; `matrix` is green when tests/nix-minimal-core.sh passes
# over the plugin-free, the default and the fixture-plugin output. Every
# attribute is a profile's (wm-profile.nix): `personal` is the package a
# deployment with these arguments installs, so a configuration that takes
# both from one call installs the store path it judged.
#   nix-build -E 'with import <nixpkgs> {}; callPackage ./verify.nix {}' -A matrix
#   nix-build -E '... callPackage ./verify.nix {}' -A minimal | -A default | -A fixture
#   nix-build -E '... callPackage ./verify.nix { pluginSources = {...}; settings = {...}; }' -A personal
#   nix-build -E '... callPackage ./verify.nix { plugins = [ "Zen" ]; barHost = false; }' -A personal
{ callPackage, plugins ? null, pluginSources ? { }, settings ? null, barHost ? null }:
let
  profile = (callPackage ./wm-profile.nix { }).mkProfile { inherit plugins pluginSources settings barHost; };
in
{
  minimal = profile.cells.minimal.package;
  default = profile.cells.default.package;
  fixture = profile.cells.fixture.package;
  personal = profile.package;
  matrix = profile.checks.matrix;
}
