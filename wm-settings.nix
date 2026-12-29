{ lib }:
let
  inherit (lib) mkOption types;
  string = types.either types.str types.path;
in
(lib.modules.evalModules {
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
                    windows-move = mkOption { type = types.bool; default = true; };
                    workspace-switch = mkOption { type = types.enum [ "cover" "drain" ]; default = "cover"; };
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
                  };
                };
                default = { };
              };
              window = mkOption {
                type = types.submodule {
                  options = {
                    rule = mkOption {
                      type = types.listOf (types.submodule {
                        options = {
                          app-id = mkOption { type = types.str; default = ""; };
                          owner = mkOption { type = types.str; default = ""; };
                          title-contains = mkOption { type = types.str; default = ""; };
                          action = mkOption { type = types.enum [ "tile" "float" "ignore" ]; };
                        };
                      });
                      default = [ ];
                    };
                  };
                };
                default = { };
              };
              panel = mkOption {
                type = types.submodule {
                  options = {
                    width-fraction = mkOption { type = types.numbers.between 0 0.6; default = 0.25; };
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
              bar-clock = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              drop-indicator = mkOption {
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
              overview = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
              panel = mkOption {
                type = types.submodule {
                  options = {
                    width-fraction = mkOption { type = types.numbers.between 0 0.6; default = 0.25; };
                    width = mkOption { type = types.numbers.between 160 4096; default = 420.0; };
                    app = mkOption {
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
})
// {
  # The lists that are tables: one [plugin.<name>.<table>.<n>] per entry, and no line when empty.
  tables = [ "plugin.panel.app" "window.rule" ];
  # The sections a file wrote under a plugin's alias (Config.sectionAliases), for wm-config.nix:
  # `core.<name>` renders [<name>] under `own`, and `lists` names each table as the older spelling did.
  sectionAliases = [
    { name = "panel"; own = "plugin.panel"; lists = { apps = "app"; }; }
  ];
}
