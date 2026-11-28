{ callPackage, plugins ? null, pluginSources ? { }, extraFrameworks ? [ ] }:
callPackage ./mac-overflow-overview-build.nix { inherit plugins pluginSources extraFrameworks; }
