# The Home Manager module against a Home Manager: three homes are built, never switched, and what
# each holds is read against the profile it was built from (read.sh reads one):
# the example (every built-in plugin, no configuration), the plugin-free build, and one with a
# configuration the installed plugins accept.
{
  pkgs,
  home-manager,
}:
let
  inherit (pkgs) lib runCommand;
  home =
    extra:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        ./darwin.nix
        {
          home.username = "wm-example";
          home.homeDirectory = "/Users/wm-example";
          home.stateVersion = "26.05";
          targets.darwin.copyApps.enable = true;
        }
        extra
      ];
    };
  settings = { core.visible-columns = 3; };
  example = home ./example.nix;
  bare = home {
    services.wm.enable = true;
    services.wm.plugins = [ ];
  };
  configured = home {
    services.wm.enable = true;
    services.wm.settings = settings;
  };
  profiles = {
    example = pkgs.callPackage ../default.nix { };
    bare = pkgs.callPackage ../default.nix { plugins = [ ]; };
    configured = pkgs.callPackage ../default.nix { settings = settings; };
  };
  host = example.config.services.wm.accessibilityHost;
  # One home against what it must hold: the activation package, the package, the accessibility
  # host, the configuration file the package carries (or none), and whether the selection has a
  # bar job.
  read =
    name: home: package: config: bar:
    runCommand "wm-home-manager-${name}" { } ''
      bash ${./read.sh} ${home.config.home.activationPackage} ${package} ${host} ${
        if config == null then "-" else config
      } ${lib.boolToString bar}
      touch $out
    '';
  reads = {
    example = read "example" example profiles.example null true;
    bare = read "bare" bare profiles.bare null false;
    configured = read "configured" configured profiles.configured profiles.configured.passthru.config true;
  };
in
runCommand "wm-home-manager-check" { inherit (reads) example bare configured; } ''
  for read in "$example" "$bare" "$configured"; do
    [ -e "$read" ] || exit 1
  done
  touch "$out"
''
// {
  passthru.homes = {
    inherit example bare configured;
  };
}
