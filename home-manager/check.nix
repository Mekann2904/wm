# The Home Manager module against a Home Manager: five homes are built, never switched, and what
# each holds is read against the profile it was built from (read.sh reads one):
# the example (every built-in plugin, no configuration), the plugin-free build, one with a
# configuration the installed plugins accept, one with another accessibility host, and one of
# another user whose profile is where a Home Manager under nix-darwin puts it. The activation's
# handover (activation-check.nix) runs its scenarios over the first four.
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
  # The setting is written out: README's third example is a copy of these lines.
  configured = home {
    services.wm.enable = true;
    services.wm.settings.core.visible-columns = 3;
  };
  otherHost = home {
    services.wm.enable = true;
    services.wm.accessibilityHost = (pkgs.callPackage ../accessibility-host/default.nix { }).overrideAttrs (_: {
      postInstall = "touch $out/another-build";
    });
  };
  # Another user, installed as a Home Manager under nix-darwin installs a home (useUserPackages):
  # the profile is the user's under /etc/profiles, not the home's .nix-profile.
  otherUser = home {
    services.wm.enable = true;
    home.username = lib.mkForce "wm-other";
    home.homeDirectory = lib.mkForce "/Users/wm-other";
    submoduleSupport.enable = true;
    submoduleSupport.externalPackageInstall = true;
  };
  profiles = {
    example = pkgs.callPackage ../default.nix { };
    bare = pkgs.callPackage ../default.nix { plugins = [ ]; };
    configured = pkgs.callPackage ../default.nix { settings = settings; };
  };
  # One home against what it must hold: the activation package, the package, the accessibility
  # host, the configuration file the package carries (or none), whether the selection has a bar
  # job, and the binary the daemon reports.
  # `places` is the reader's last arguments: the home's directory and its profile directory, or
  # nothing for the example user's.
  read =
    name: home: package: config: bar: places:
    runCommand "wm-home-manager-${name}" { } ''
      bash ${./read.sh} ${home.config.home.activationPackage} ${package} ${
        home.config.services.wm.accessibilityHost
      } ${if config == null then "-" else config} ${lib.boolToString bar} ${package.passthru.bare}/bin/wm ${places}
      touch $out
    '';
  reads = {
    example = read "example" example profiles.example null true "";
    bare = read "bare" bare profiles.bare null false "";
    configured = read "configured" configured profiles.configured profiles.configured.passthru.config true "";
    otherHost = read "otherHost" otherHost profiles.example null true "";
    otherUser = read "otherUser" otherUser profiles.example null true "/Users/wm-other ${otherUser.config.home.profileDirectory}";
  };
in
runCommand "wm-home-manager-check" { inherit (reads) example bare configured otherHost otherUser; } ''
  for read in "$example" "$bare" "$configured" "$otherHost" "$otherUser"; do
    [ -e "$read" ] || exit 1
  done
  touch "$out"
''
// {
  passthru = {
    homes = {
      inherit example bare configured otherHost otherUser;
    };
    # What each home installs, as the handover's check points the activation's calls at its stubs.
    packages = {
      example = profiles.example;
      bare = profiles.bare;
      configured = profiles.configured;
      otherHost = profiles.example;
    };
  };
}
