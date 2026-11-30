{ lib }:
let
  inherit (lib) mkOption types;
  string = types.either types.str types.path;
in
lib.modules.evalModules {
  modules = [
    ({ ... }: {
      options = {
        core = mkOption {
          type = types.submodule {
            options = {
              visible-columns = mkOption { type = types.ints.between 2 4; default = 2; };
              layout = mkOption {
                type = types.submodule {
                  options = {
                    inner-gap = mkOption { type = types.numbers.nonnegative; default = 8.0; };
                    outer-gap = mkOption { type = types.numbers.nonnegative; default = 8.0; };
                  };
                };
                default = { };
              };
              border = mkOption {
                type = types.submodule {
                  options = {
                    size = mkOption { type = types.numbers.nonnegative; default = 3.0; };
                    active-color = mkOption { type = string; default = "#7aa2f7"; };
                    active-color-secondary = mkOption { type = string; default = "#bb9af7"; };
                    active-angle = mkOption { type = types.number; default = 45.0; };
                    inactive-color = mkOption { type = string; default = "#292e42"; };
                    corner-radius = mkOption { type = types.numbers.nonnegative; default = 10.0; };
                  };
                };
                default = { };
              };
              "border.corner-radius-overrides" = mkOption { type = types.attrsOf types.number; default = { }; };
              animation = mkOption {
                type = types.submodule {
                  options = {
                    duration-ms = mkOption { type = types.number; default = 0.0; };
                  };
                };
                default = { };
              };
              overview = mkOption {
                type = types.submodule {
                  options = {
                    maximum-scale = mkOption { type = types.number; default = 0.9; };
                    sidebar-background = mkOption { type = string; default = "#141414"; };
                  };
                };
                default = { };
              };
              capture = mkOption {
                type = types.submodule {
                  options = {
                    frame-interval-ms = mkOption { type = types.number; default = 33.0; };
                    idle-frame-interval-ms = mkOption { type = types.number; default = 1000.0; };
                  };
                };
                default = { };
              };
              panel = mkOption {
                type = types.submodule {
                  options = {
                    width-fraction = mkOption { type = types.number; default = 0.25; };
                    width = mkOption { type = types.numbers.between 160 4096; default = 420.0; };
                    apps = mkOption {
                      type = types.listOf (types.submodule {
                        options = {
                          bundle-identifier = mkOption { type = string; default = ""; };
                          owner-name = mkOption { type = string; default = ""; };
                          title-contains = mkOption { type = string; default = ""; };
                          launch-argument = mkOption { type = string; default = ""; };
                        };
                      });
                      default = [ ];
                    };
                  };
                };
                default = { };
              };
            };
          };
          default = { };
        };
        binds = mkOption { type = types.attrsOf types.str; default = { }; };
        plugin = mkOption {
          type = types.submodule {
            freeformType = types.attrsOf types.anything;
            options = {
              active-border = mkOption {
                type = types.submodule {
                  options = {
                    glow-color = mkOption { type = string; default = ""; };
                    glow-radius = mkOption { type = types.number; default = 10.0; };
                  };
                };
                default = { };
              };
              agent-monitor = mkOption {
                type = types.submodule {
                  options = {
                    remote-hosts = mkOption { type = types.listOf types.str; default = [ ]; };
                  };
                };
                default = { };
              };
              bar-clock = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              caps-overlay = mkOption {
                type = types.submodule {
                  options = {
                    enabled = mkOption { type = types.bool; default = true; };
                    bundle-identifier = mkOption { type = string; default = "com.vivaldi.Vivaldi"; };
                    launch-argument = mkOption { type = string; default = "--new-window"; };
                  };
                };
                default = { };
              };
              controller-mode = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              dns = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              input-profile = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              launcher = mkOption {
                type = types.submodule {
                  options = {
                    double-tap-bundle-identifier = mkOption { type = string; default = ""; };
                    double-tap-argument = mkOption { type = string; default = ""; };
                    double-tap-no-match-argument = mkOption { type = string; default = ""; };
                    triple-tap-bundle-identifier = mkOption { type = string; default = ""; };
                    triple-tap-argument = mkOption { type = string; default = ""; };
                    triple-tap-no-match-argument = mkOption { type = string; default = ""; };
                  };
                };
                default = { };
              };
              maximize = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              transitions = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              wallpaper = mkOption {
                type = types.submodule {
                  options = {
                    directory = mkOption { type = string; default = ""; };
                  };
                };
                default = { };
              };
              zen = mkOption {
                type = types.submodule {
                  options = {
                    width-fraction = mkOption { type = types.number; default = 0.6; };
                  };
                };
                default = { };
              };
            };
          };
          default = { };
        };
      };
    })
  ];
}
