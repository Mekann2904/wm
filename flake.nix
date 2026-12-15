# The repository as a flake: the same profile function, the same package and the same checks
# as default.nix, lib.nix and verify.nix, with the nixpkgs pinned here instead of the one
# NIX_PATH names. There is one implementation: every output calls the files below.
#   nix build .#default       the package a deployment installs (every built-in plugin, no settings)
#   nix build .#minimal       the package with no plugin
#   nix build .#fixture       the package with the fixture plugin
#   nix flake check           builds those, the verification matrix and the Home Manager module
#                             (its homes, and the handover of a running daemon against stubs)
#   lib.wm.mkProfile pkgs     the profile function for a consumer that holds its own `pkgs`
#   darwinHomeManagerModules  the Home Manager module of home-manager/darwin.nix
# The legacy entries take the same nixpkgs from NIX_PATH; tools/nix-profile-check.py holds
# the two to one source and one package. aarch64-darwin is the system the checks were judged
# on; x86_64-darwin is not built here. home-manager is pinned to the revision the module is
# judged against.
{
  description = "wm, a tiling window manager for macOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/6f06d204d8f2d8761d9da78778745974a3216381";
    home-manager = {
      url = "github:nix-community/home-manager/3cd22efe6471dc7365c822bd9ad73a21e55f38fb";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, home-manager }:
    let
      forSystem = nixpkgs.lib.genAttrs [ "aarch64-darwin" ];
    in
    {
      lib.wm.mkProfile = pkgs: (pkgs.callPackage ./lib.nix { }).mkProfile;

      darwinHomeManagerModules = rec {
        wm = ./home-manager/darwin.nix;
        default = wm;
      };

      packages = forSystem (system:
        let pkgs = nixpkgs.legacyPackages.${system};
        in {
          default = pkgs.callPackage ./default.nix { };
          inherit (pkgs.callPackage ./verify.nix { }) minimal fixture;
        });

      checks = forSystem (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          verify = pkgs.callPackage ./verify.nix { };
        in
        {
          inherit (verify) matrix;
          deployment = verify.personal;
          homeManager = import ./home-manager/check.nix { inherit pkgs home-manager; };
          activation = import ./home-manager/activation-check.nix { inherit pkgs home-manager; };
        });
    };
}
