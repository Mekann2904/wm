# The repository root is the package: `pkgs.callPackage ./wm { … }` returns what a
# deployment installs. With `settings` it carries config.toml and a wrapper that starts
# `wm --config` with it. The whole profile stays reachable as `wm.profile`: the compiled
# build (`bare`), the rendered configuration (`config`) and the checks (`checks.matrix`,
# `checks.deployment`). wm-profile.nix has the arguments; lib.nix is the other entry.
{ callPackage
, plugins ? null
, pluginSources ? { }
, settings ? null
, barHost ? null
}:
let
  profile = (callPackage ./wm-profile.nix { }).mkProfile { inherit plugins pluginSources settings barHost; };
in
profile.package
