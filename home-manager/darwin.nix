# Home Manager for macOS: one profile of this repository installed in the home, the launchd jobs
# that run it, the checks a switch builds first, and the handover of a running daemon at a switch.
# `services.wm` takes the four arguments of `mkProfile`, or a package or a profile built elsewhere.
# The selection decides the bar job: the build stamps what it linked on the package
# (`passthru.selection`), and the module reads the stamp.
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
  label = config.launchd.agents.wm.config.Label;
  barLabel = config.launchd.agents.wm-bar.config.Label;
  # The activation calls the package by its store path: the home's profile is not switched yet on
  # every path into an activation. The binary `wm status` names is the build behind a wrapper.
  wm = "${installed}/bin/wm";
  launchctl = "/bin/launchctl";
  executable = "${if installed ? passthru.bare then installed.passthru.bare else installed}/bin/wm";
  # What a generation runs, one line each: the next activation compares it with the one before.
  stamp = "package ${installed}\nexecutable ${executable}\nhost ${host}";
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

  # What the activation asks the daemon. The socket closed (the CLI's own words for no daemon) is
  # the previous daemon gone: a busy one answers late or not at all, and is still there. The path
  # `wm status` names is the build of the one answering.
  probes = ''
    wmAsk() {   # gone, busy, or the path of the build answering
      local answer
      if answer=$('${wm}' status 2>&1); then jq -r '.executablePath // empty' <<< "$answer"
      elif [[ "$answer" == *"cannot connect"* ]]; then echo gone
      else echo busy; fi
    }
    wmGone() { [[ "$(wmAsk)" == gone ]]; }
    wmExe() { local answer; answer=$(wmAsk); [[ $answer == gone || $answer == busy ]] || echo "$answer"; }
    wmWho() {   # gone, busy or a path, in words
      case $1 in gone) echo "nothing answers";; busy) echo "no answer comes within the CLI's timeout";; *) echo "$1 answers";; esac
    }
  '';
  # The handover, before setupLaunchAgents can start this generation. When what the previous
  # generation stamped is not what this one runs, or nothing is known of it, the daemon that runs
  # is ended: prepare-restart keeps the parked windows parked; a daemon that did not end in time is
  # ended by launchd, which restores them. The blocks leave the activation's errexit as they found
  # it and never fail the switch: what could not be done is said.
  handover = ''
    set +e
    wmChanged=1
    wmForced=0
    if [[ -n "''${oldGenPath:-}" && -e "$oldGenPath/wm.stamp" ]] && cmp -s "$oldGenPath/wm.stamp" "$newGenPath/wm.stamp"; then
      wmChanged=0
    fi
    if [[ "$wmChanged" == 1 ]]; then
      verboseEcho "wm: ending the daemon of the previous generation"
      '${wm}' prepare-restart >/dev/null 2>&1 || true
      for _ in $(seq 1 12); do
        wmGone && break
        sleep 0.25
      done
      wmAnswer=$(wmAsk)
      if [[ "$wmAnswer" != gone ]] && '${launchctl}' print "gui/$UID/${label}" >/dev/null 2>&1; then
        verboseEcho "wm: the daemon did not end; launchd restarts its job"
        wmForced=1
        '${launchctl}' kickstart -k "gui/$UID/${label}"
        for _ in $(seq 1 12); do
          wmAnswer=$(wmAsk)
          [[ "$wmAnswer" == gone || "$wmAnswer" == '${executable}' ]] && break
          sleep 0.25
        done
      fi
      if [[ "$wmAnswer" != gone && "$wmAnswer" != '${executable}' ]]; then
        # What is said is what was seen: a daemon no job holds, or one still answering after launchd's restart.
        if [[ "$wmForced" == 1 ]]; then
          warnEcho "wm: launchd was asked to restart ${label}; $(wmWho "$wmAnswer") that is not this generation's binary ('${executable}'). See launchctl print gui/$UID/${label}"
        else
          warnEcho "wm: the daemon of the previous generation is still there ($(wmWho "$wmAnswer"); this generation's binary is '${executable}'), and no job named ${label} holds it. Stop it, then run: launchctl kickstart gui/$UID/${label}"
        fi
      fi
    fi
    set -e
  '';
  # The start, after setupLaunchAgents: this generation's daemon answers `wm status` or the switch
  # says so. kickstart's success is launchd's word; the daemon's answer is the proof. A running job
  # is kicked once (a stopped one starts), and only a job whose daemon stays silent is kicked hard.
  # The bar is kicked hard when wm changed and the selection has a bar job: nothing answers for it,
  # so launchd's word is all there is.
  start = ''
    set +e
    if [[ "''${wmChanged:-1}" == 1 ]]; then
      ${probes}
      wmTarget="gui/$UID/${label}"
      wmUp() {
        for _ in $(seq 1 20); do
          [[ "$(wmExe)" == '${executable}' ]] && return 0
          sleep 0.25
        done
        return 1
      }
      if wmUp; then
        verboseEcho "wm: the daemon of this generation answers"
      else
        if '${launchctl}' print "$wmTarget" >/dev/null 2>&1; then
          '${launchctl}' kickstart "$wmTarget"
        else
          '${launchctl}' bootstrap "gui/$UID" "$HOME/Library/LaunchAgents/${label}.plist"
        fi
        if wmUp; then
          verboseEcho "wm: the daemon of this generation answers after $wmTarget was started"
        else
          '${launchctl}' kickstart -k "$wmTarget"
          wmUp || warnEcho "wm: no daemon of this generation answers after $wmTarget was started ($(wmWho "$(wmAsk)")). See launchctl print $wmTarget, then run: launchctl kickstart -k $wmTarget"
        fi
      fi
      ${lib.optionalString barJob '' '${launchctl}' kickstart -k "gui/$UID/${barLabel}" >/dev/null 2>&1 || true ''}
    fi
    set -e
  '';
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
        check a switch builds is the package itself. When its `bin/wm` is a
        wrapper, `passthru.bare` names the package holding the binary, the path
        `wm status` reports. The four arguments above stay unset.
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
      {
        assertion = config.launchd.enable;
        message = "services.wm needs launchd.enable: the daemon and the bar are launchd jobs";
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

    home.extraBuilderCommands = ''
      printf '%s\n' '${stamp}' > "$out/wm.stamp"
    '';

    home.activation.wmHandover = lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] (
      probes + "\n" + handover
    );
    home.activation.wmStart = lib.hm.dag.entryAfter [ "setupLaunchAgents" ] start;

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
