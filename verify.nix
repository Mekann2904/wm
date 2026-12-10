# The verification matrix: the package under each plugin selection, and the
# probe that compares the cells. A cell is green when nix builds it and its
# check phase passes; `matrix` is green when tests/nix-minimal-core.sh passes
# over the plugin-free, the default and the fixture-plugin output.
#   nix-build -E 'with import <nixpkgs> {}; callPackage ./verify.nix {}' -A matrix
#   nix-build -E '... callPackage ./verify.nix {}' -A minimal | -A default | -A fixture
#   nix-build -E '... callPackage ./verify.nix { pluginSources = {...}; }' -A personal
# A configuration that requires the matrix adds cells to its build, for
# example home-manager's home.checks = [ matrix personal ]. The personal cell takes the
# settings a deployment passes too, so it is the store path that deployment installs when
# both come from one callPackage.
{ callPackage, stdenv, swift, apple-sdk_14, pluginSources ? { }, settings ? null }:
let
  minimal = callPackage ./default.nix { plugins = [ ]; };
  default = callPackage ./default.nix { };
  fixture = callPackage ./default.nix { plugins = [ "Fixture" ]; pluginSources = { Fixture = ./tests/fixture-plugin; }; };
in
{
  inherit minimal default fixture;
  personal = callPackage ./default.nix { inherit pluginSources settings; };
  # The probe needs the toolchain the package's check phase has: nm, strings,
  # xcrun and swift-demangle come with swift and the SDK.
  matrix = stdenv.mkDerivation {
    name = "wm-verification-matrix";
    unpackPhase = ":";
    nativeBuildInputs = [ swift ];
    buildInputs = [ apple-sdk_14 ];
    bare = minimal;
    full = default;
    external = fixture;
    passthru.cells = { inherit minimal default fixture; };
    installPhase = ''
      bash ${./tests/nix-minimal-core.sh} "$bare" "$full" "$external" > "$out"
    '';
  };
}
