# The repository as a flake: the same profile function, the same package and the same checks
# as default.nix, lib.nix and verify.nix, with the nixpkgs pinned here instead of the one
# NIX_PATH names. There is one implementation: every output calls the files below.
#   nix build .#default       the package a deployment installs (every built-in plugin, no settings)
#   nix build .#minimal       the package with no plugin
#   nix build .#fixture       the package with the fixture plugin
#   nix flake check           builds those and the verification matrix
#   lib.wm.mkProfile pkgs     the profile function for a consumer that holds its own `pkgs`
# The legacy entries take the same nixpkgs from NIX_PATH; tools/nix-profile-check.py holds
# the two to one source and one package. aarch64-darwin is the system the checks were judged
# on; x86_64-darwin is not built here.
{
  description = "wm, a tiling window manager for macOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/6f06d204d8f2d8761d9da78778745974a3216381";

  outputs = { self, nixpkgs }:
    let
      forSystem = nixpkgs.lib.genAttrs [ "aarch64-darwin" ];
    in {
      lib.wm.mkProfile = pkgs: (pkgs.callPackage ./lib.nix { }).mkProfile;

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
        in {
          inherit (verify) matrix;
          deployment = verify.personal;
        });
    };
}
