# `mkProfile` for a consumer that holds `pkgs` and the root of this repository:
#   wm = pkgs.callPackage "${wmSrc}/lib.nix" { };
#   profile = wm.mkProfile { plugins = [ "Overview" "Panel" ]; settings = { core.visible-columns = 3; }; };
#   home.packages = [ profile.package ];
#   home.checks = [ profile.checks.matrix profile.checks.deployment ];
# `callPackage` supplies the toolchain, so one call covers build and checks.
# default.nix returns `profile.package` for a consumer that calls the root directly.
{ callPackage }:
{
  mkProfile = (callPackage ./wm-profile.nix { }).mkProfile;
}
