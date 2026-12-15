# Home Manager for macOS: one profile of this repository installed in the home, the launchd jobs
# that run it, and the checks a switch builds first. `services.wm` takes the four arguments of
# `mkProfile`, or a package or a profile built elsewhere. The selection decides the bar job: the
# build stamps what it linked on the package (`passthru.selection`), and the module reads the stamp.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.wm;
  inherit (lib) mkIf mkEnableOption mkOption types;
  own = (pkgs.callPackage ../lib.nix { }).mkProfile {
    inherit (cfg) plugins pluginSources settings barHost;
  };
  given = if cfg.profile != null then "services.wm.profile" else if cfg.package != null then "services.wm.package" else null;
  installed =
    if cfg.profile != null then cfg.profile.package
    else if cfg.package != null then cfg.package
    else own.package;
  matrix =
    if cfg.profile != null then cfg.profile.checks.matrix
    else if cfg.package == null then own.checks.matrix
    else null;
  configFile =
    if cfg.profile != null then cfg.profile.config
    else if cfg.package == null then own.config
    else installed.passthru.config or null;
  selection = (installed.passthru.bare or installed).passthru.selection or null;
  # The bar job follows what the build linked: a bar half makes it, a host with nothing to show does
  # not. A half the evaluation could not read (a derivation's manifest) was read by the build.
  barJob = selection != null && (selection.barHalves != [ ] || (selection.barEnabled && selection.barUnread != [ ]));
  host = cfg.accessibilityHost;
  hostExecutable = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}/${host.pname}.app/Contents/MacOS/${host.pname}";
  cli = "${config.home.profileDirectory}/bin/wm";
  keepRunning = {
    RunAtLoad = true;
    KeepAlive.SuccessfulExit = false;
    ProcessType = "Interactive";
  };
  # An argument set beside a package or a profile, by its option's name.
  beside =
    lib.optional (cfg.plugins != null) "services.wm.plugins"
    ++ lib.optional (cfg.pluginSources != { }) "services.wm.pluginSources"
    ++ lib.optional (cfg.settings != null) "services.wm.settings"
    ++ lib.optional (cfg.barHost != null) "services.wm.barHost";
in
{
  options.services.wm = {
    enable = mkEnableOption "wm";

    plugins = mkOption {
      type = types.nullOr (types.listOf types.str);
      default = null;
      description = ''
        The plugins to build, by name: every built-in plugin and every name of
        {option}`services.wm.pluginSources` when null, or a list in the order given.
        The argument `plugins` of wm's `mkProfile`.
      '';
    };

    pluginSources = mkOption {
      type = types.attrsOf (types.either types.path types.package);
      default = { };
      description = ''
        External plugins by the name the selection lists: a directory, or a
        derivation holding one. The argument `pluginSources` of `mkProfile`.
      '';
    };

    settings = mkOption {
      type = types.nullOr (types.attrsOf types.anything);
      default = null;
      description = ''
        The configuration as nix, rendered by wm's schema into the TOML file
        the installed package carries (`core`, `binds`, `plugin`). null installs
        the package without a configuration.
      '';
    };

    barHost = mkOption {
      type = types.nullOr types.bool;
      default = null;
      description = ''
        Whether the build links the status-bar host. Unset, a non-empty selection
        does; false refuses a selected plugin with a bar half; true asks for the
        host. The bar job follows it and the halves of the selection.
      '';
    };

    package = mkOption {
      type = types.nullOr types.package;
      default = null;
      description = ''
        A package built by this repository elsewhere, installed as it is: it
        carries the configuration and the selection it was built with, and the
        check a switch builds is the package itself. The four arguments above
        stay unset.
      '';
    };

    profile = mkOption {
      type = types.nullOr types.raw;
      default = null;
      description = ''
        The value of wm's `mkProfile` built elsewhere: its `package` is installed,
        its `checks` are built first and its `config` is the file the legacy XDG
        path links to. The four arguments above stay unset.
      '';
    };

    verification = mkOption {
      type = types.enum [
        "all"
        "deployment"
        "none"
      ];
      default = "all";
      description = ''
        What a switch builds before it installs: `all`, the verification matrix
        of the repository beside the package; `deployment`, the package alone;
        `none`, nothing.
      '';
    };

    accessibilityHost = mkOption {
      type = types.package;
      default = pkgs.callPackage ../accessibility-host/default.nix { };
      description = ''
        The process launchd starts and macOS authorizes for accessibility; it
        starts the daemon as its child, so the grant outlives a rebuild.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.package == null || cfg.profile == null;
        message = "services.wm.package and services.wm.profile are both set: install one of them";
      }
      {
        assertion = given == null || beside == [ ];
        message = "${given} is set and ${builtins.head beside} with it: a package carries the selection and the configuration it was built with; pass the four arguments alone and let the module build the profile";
      }
      {
        assertion = matrix != null || cfg.verification != "all";
        message = "services.wm.verification is all and services.wm.package names no matrix: the matrix is built from the repository a profile comes from; pass services.wm.profile, or set verification to deployment or none";
      }
      {
        assertion = cfg.package == null || selection != null;
        message = "services.wm.package was not built by this repository (its passthru has no selection): the bar job follows what the build linked";
      }
      {
        assertion = config.targets.darwin.copyApps.enable;
        message = "services.wm needs targets.darwin.copyApps.enable: launchd starts the accessibility host from the Applications folder the grant names";
      }
    ];

    home.packages = [
      installed
      host
    ];

    home.checks =
      if cfg.verification == "none" then [ ]
      else if cfg.verification == "deployment" || matrix == null then [ installed ]
      else [
        matrix
        installed
      ];

    # The path the configuration had before the package carried it: a link to the one file.
    xdg.configFile."mac-overflow-overview/config.toml" = mkIf (configFile != null) {
      source = "${installed}/share/wm/config.toml";
    };

    # The daemon is a child of the accessibility host: the job is the host, with the home's wm.
    launchd.agents.wm = {
      enable = true;
      config = keepRunning // {
        ProgramArguments = [
          hostExecutable
          cli
        ];
      };
    };

    launchd.agents.wm-bar = mkIf barJob {
      enable = true;
      config = keepRunning // {
        ProgramArguments = [
          cli
          "bar"
        ];
      };
    };
  };
}
