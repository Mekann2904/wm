#!/usr/bin/env bash
# The handover of a running wm at a Home Manager activation, against stubs.
#
# The module's two blocks, as four of the built homes hold them, run here with the wm and the launchctl
# they call pointed at this script under two names (activation-check.nix does the pointing): a call
# is logged, and it moves a world kept in files. In that world the daemon of the previous generation
# holds the single-instance lock as wm gives it (a daemon launchd starts exits 0 while another one
# holds it), launchd ends the instance of a job before it starts another, and Home Manager's own
# setupLaunchAgents stands between the two blocks, doing what its text does to the installed
# plists. Nothing reaches a launchd, a daemon or a clock: sleep is a function, and the shell has
# `set -euo pipefail` as the activation script has it.
#
#   activation-check.sh --run LIBRARY STUBS NAME=GENERATION,HANDOVER,START ...   the scenarios
#   activation-check.sh, as `wm` or `launchctl` under STUBS                       a stub
set -euo pipefail

# ---- the stubs ------------------------------------------------------------------------------------------------

# A world is $WM_STUB: `daemon` is previous, new or none; `job` and `bar` are unloaded, stopped or
# running; `previous-exe` and `new-exe` are what the two daemons answer `wm status`; a flag file
# is what goes wrong: busy (the daemon answers no call within the CLI's timeout), stuck (it answers
# but never ends), late=N (prepare-restart timed out and lands after N answers), byhand (the
# previous daemon is not the job's process: started by hand, it survives launchd's restart), fails
# (the new daemon cannot start), slow=N (the new daemon answers after N calls). `calls` and
# `events` are the logs.
log() { echo "$*" >> "${WM_STUB_LOG:-$WM_STUB/calls}"; }
held() { cat "$WM_STUB/$1"; }
cannot_connect() {
  echo "cannot connect to $HOME/Library/Application Support/mac-overflow-overview/ipc.sock — is the daemon running? (wm daemon)" >&2
  return 1
}
timed_out() { echo "wm: timed out waiting for the daemon's response (is it busy?)" >&2; return 1; }
# A start of a job: the bar comes up; the new daemon takes the lock unless the previous one holds it.
start_job() {
  if [[ $1 == bar ]]; then echo running > "$WM_STUB/bar"; return; fi
  if [[ $(held daemon) == previous ]]; then
    echo "new daemon: primary daemon already running; exiting" >> "$WM_STUB/events"
    echo stopped > "$WM_STUB/job"
    return
  fi
  if [[ -e $WM_STUB/fails ]]; then
    echo "new daemon: cannot start; exiting" >> "$WM_STUB/events"
    echo stopped > "$WM_STUB/job"
    return
  fi
  echo new > "$WM_STUB/daemon"
  [[ -e $WM_STUB/slow-flag ]] && cp "$WM_STUB/slow-flag" "$WM_STUB/slow"
  echo running > "$WM_STUB/job"
}
stub_wm() {
  local daemon n
  log "wm $*"
  daemon=$(held daemon)
  case "${1:-}" in
    prepare-restart)
      if [[ $daemon == previous && ! -e $WM_STUB/busy && ! -e $WM_STUB/stuck && ! -e $WM_STUB/late ]]; then
        echo none > "$WM_STUB/daemon"; echo stopped > "$WM_STUB/job"   # state on disk; it and its broker exit
        return 0
      fi
      if [[ $daemon == previous ]]; then timed_out; else cannot_connect; fi ;;
    status)
      if [[ $daemon == previous ]]; then
        [[ -e $WM_STUB/busy ]] && { timed_out; return; }
        if [[ -e $WM_STUB/late ]]; then
          n=$(held old-polls); echo $((n - 1)) > "$WM_STUB/old-polls"
          if [[ $n -le 1 ]]; then echo none > "$WM_STUB/daemon"; echo stopped > "$WM_STUB/job"; fi   # the late request lands after this answer
        fi
      fi
      if [[ $daemon == new && -e $WM_STUB/slow ]]; then
        n=$(held slow); echo $((n - 1)) > "$WM_STUB/slow"; [[ $n -gt 0 ]] && daemon=none
      fi
      case $daemon in
        previous) printf '{ "executablePath" : "%s" }\n' "$(held previous-exe)" ;;
        new) printf '{ "executablePath" : "%s" }\n' "$(held new-exe)" ;;
        *) cannot_connect ;;
      esac ;;
    *) echo "wm stub: not a command the activation sends: $*" >&2; return 2 ;;
  esac
}
stub_launchctl() {
  local job=job state
  log "launchctl $*"
  [[ "$*" == *wm-bar* ]] && job=bar   # the label, or the installed plist's name
  state=$(held "$job")
  case "${1:-}" in
    print)
      if [[ $state == unloaded ]]; then echo "Could not find service" >&2; return 113; fi ;;
    bootstrap) start_job "$job" ;;
    kickstart)
      if [[ $state == unloaded ]]; then echo "Could not find service" >&2; return 113; fi
      # launchd ends the running instance first; a daemon that is not the job's survives.
      if [[ "${2:-}" == -k && $job == job && ! -e $WM_STUB/byhand ]]; then echo none > "$WM_STUB/daemon"; fi
      start_job "$job" ;;
    bootout)
      if [[ $job == job && -e $WM_STUB/byhand ]]; then :; else echo none > "$WM_STUB/daemon"; fi
      echo unloaded > "$WM_STUB/$job" ;;
    *) echo "launchctl stub: not a subcommand the activation sends: $*" >&2; return 2 ;;
  esac
}
case "$(basename "$0")" in
  wm) set +e; stub_wm "$@"; exit $? ;;
  launchctl) set +e; stub_launchctl "$@"; exit $? ;;
esac

# ---- the scenarios -------------------------------------------------------------------------------------------

[[ "${1:-}" == --run && $# -ge 3 ]] || { echo "usage: activation-check.sh --run LIBRARY STUBS NAME=GENERATION,HANDOVER,START..." >&2; exit 2; }
source "$2"
launchctl=$3/launchctl
shift 3
label=org.nix-community.home.wm
bar=$label-bar
T=$(mktemp -d)
checks=0
scenarios=0
say() { checks=$((checks + 1)); echo "activation check: $*"; }
fail() {   # what failed, then what the blocks said
  echo "activation check FAIL: $*" >&2
  if [[ -n ${W:-} && -e $out ]]; then tail -n 12 "$out" | sed 's/^/  | /' >&2; fi
  exit 1
}
sleep() { :; }
times() { local i; for ((i = 0; i < $1; i++)); do echo "$2"; done; }
for argument in "$@"; do
  name=${argument%%=*}
  IFS=, read -r generation handover start <<< "${argument#*=}"
  declare "dir_$name=$generation" "handover_$name=$handover" "start_$name=$start"
  declare "exe_$name=$(sed -n 's/^executable //p' "$generation/wm.stamp")"
done
dir() { local v="dir_$1"; echo "${!v}"; }
text() { local v="$1_$2"; echo "${!v}"; }
[[ $exe_example != "$exe_bare" && $exe_configured == "$exe_example" ]] \
  || fail "the scenarios need the plugin-free home of another build, and the configured one of the example's"

world() {   # world NAME PREVIOUS-EXE|- JOB|BAR|- ... [flags]
  local flag
  scenarios=$((scenarios + 1))
  name=$1; W=$T/$1; out=$W/out
  rm -rf "$W"; mkdir -p "$W/home/Library/LaunchAgents"
  echo none > "$W/daemon"; echo unloaded > "$W/job"; echo unloaded > "$W/bar"
  echo "$2" > "$W/previous-exe"
  [[ $2 != - ]] && echo previous > "$W/daemon"
  [[ $3 != - ]] && echo "$3" > "$W/job"
  [[ $4 != - ]] && echo "$4" > "$W/bar"
  shift 4
  for flag in "$@"; do
    case $flag in
      late=*) touch "$W/late"; echo "${flag#late=}" > "$W/old-polls" ;;
      slow=*) echo "${flag#slow=}" > "$W/slow-flag" ;;
      *) touch "$W/$flag" ;;
    esac
  done
}
installed() {   # installed NAME: the plists the previous activation installed from that home
  local plist
  for plist in "$(dir "$1")/LaunchAgents"/*.plist; do
    install -Dm444 -T "$plist" "$W/home/Library/LaunchAgents/$(basename "$plist")"
  done
}
diverged() {   # the installed daemon plist is not this generation's: a setting of the job changed
  chmod u+w "$W/home/Library/LaunchAgents/$label.plist"
  printf '\n' >> "$W/home/Library/LaunchAgents/$label.plist"
}
new_exe() { sed -n 's/^executable //p' "$(dir "$1")/wm.stamp" > "$W/new-exe"; }
hm_agents() {   # setupLaunchAgents, as its text acts on the installed plists; its calls go to `hm`
  local new="$newGenPath/LaunchAgents" old="" src dst name
  if [[ -n "${oldGenPath:-}" && -d "$oldGenPath/LaunchAgents" ]]; then old="$oldGenPath/LaunchAgents"; fi
  for src in "$new"/*.plist; do
    name=$(basename "$src"); dst="$HOME/Library/LaunchAgents/$name"
    if [[ -e $dst ]] && cmp -s "$src" "$dst"; then continue; fi
    if [[ -e $dst ]]; then WM_STUB_LOG=$hm "$launchctl" bootout --wait "gui/$UID/${name%.plist}"; fi
    install -Dm444 -T "$src" "$dst"
    WM_STUB_LOG=$hm "$launchctl" bootstrap "gui/$UID" "$dst"
  done
  if [[ -n $old ]]; then
    for src in "$old"/*.plist; do
      name=$(basename "$src")
      if [[ ! -e "$new/$name" ]]; then
        WM_STUB_LOG=$hm "$launchctl" bootout --wait "gui/$UID/${name%.plist}"
        rm -f "$HOME/Library/LaunchAgents/$name"
      fi
    done
  fi
}
blocks() {   # blocks NEW [PREVIOUS|-] [alone]: the activation from the handover to the start, in one shell
  local new=$1 previous=${2:--} hm
  new_exe "$new"
  : > "$W/calls"; : > "$W/hm"; : > "$W/events"; : > "$out"
  hm=$W/hm
  (
    export HOME="$W/home" WM_STUB="$W" VERBOSE=1
    # As the activation finds them: oldGenPath is declared and left unset on a first run.
    unset oldGenPath; newGenPath="$(dir "$new")"
    if [[ $previous != - ]]; then oldGenPath="$(dir "$previous")"; fi
    if [[ "${3:-}" != alone ]]; then
      source "$(text handover "$new")" >> "$out" 2>&1 || exit
      hm_agents
    fi
    source "$(text start "$new")" >> "$out" 2>&1 || exit
  ) || fail "$name: a block did not return to the activation"
}
expected() {   # expected NAME FILE: the file's lines, exactly, from stdin
  local want; want=$(cat)
  if [[ $(cat "$W/$2") != "$want" ]]; then fail "$name: $2 has:"$'\n'"$(sed 's/^/  /' "$W/$2")"; fi
  say "$name: $2 are as written"
}
state() {   # state NAME FILE VALUE
  if [[ $(cat "$W/$2") != "$3" ]]; then fail "$name: $2 is $(cat "$W/$2"), not $3"; fi
  say "$name: $2 is $3"
}
silent() { says "$1" not "$2"; }
says() {   # says NAME [not] REGEX: the blocks' output holds, or does not hold, a match
  if [[ ${2:-} == not ]]; then
    if grep -Eq "$3" "$out"; then fail "$name: the blocks say: $(grep -E "$3" "$out")"; fi
    say "$name: the blocks do not say $3"
  else
    if ! grep -Eq "$2" "$out"; then fail "$name: the blocks do not say: $2"$'\n'"$(sed 's/^/  /' "$out")"; fi
    say "$name: $2"
  fi
}
K="launchctl kickstart gui/$UID/$label"
KK="launchctl kickstart -k gui/$UID/$label"
PR="launchctl print gui/$UID/$label"
BK="launchctl kickstart -k gui/$UID/$bar"
plist() { echo "launchctl bootstrap gui/$UID $W/home/Library/LaunchAgents/$1.plist"; }

# 1. An unchanged activation: the stamp of the generation before is this one's. Nothing is asked.
world unchanged "$exe_example" running running
installed example
blocks example example
expected unchanged calls </dev/null
expected unchanged hm </dev/null
state unchanged daemon previous
silent unchanged "wm:"

# 2. The daemon alone changed (the plugin-free build before, the example now): the previous daemon
#    ends on prepare-restart, Home Manager adds the bar, the start kicks the stopped job once.
world daemon-alone "$exe_bare" running -
installed bare
blocks example bare
expected daemon-alone calls <<END
wm prepare-restart
$(times 22 "wm status")
$PR
$K
wm status
$BK
END
expected daemon-alone hm <<END
$(plist "$bar")
END
state daemon-alone daemon new
state daemon-alone job running
state daemon-alone bar running
says daemon-alone "wm: the daemon of this generation answers after gui/$UID/$label was started"
silent daemon-alone "is still there|launchd was asked to restart|no daemon"

# 3. The accessibility host alone changed: the package and its binary are the example's still, so
#    only the stamp's host line tells. The previous daemon ends; the job is kicked once.
world host-changed "$exe_example" running running
installed example
blocks otherHost example
expected host-changed calls <<END
wm prepare-restart
$(times 22 "wm status")
$PR
$K
wm status
$BK
END
expected host-changed hm </dev/null
state host-changed daemon new
state host-changed job running
silent host-changed "is still there|launchd was asked to restart|no daemon"

# 4. A setting of the job changed: the installed plist differs, and Home Manager boots the old job
#    out and bootstraps the new one between the blocks. The start asks and finds it; nothing is
#    kicked: started once.
world plist-changed "$exe_bare" running -
installed bare
diverged
blocks example bare
expected plist-changed calls <<END
wm prepare-restart
$(times 3 "wm status")
$BK
END
expected plist-changed hm <<END
$(plist "$bar")
launchctl bootout --wait gui/$UID/$label
$(plist "$label")
END
state plist-changed daemon new
state plist-changed job running
silent plist-changed "launchctl kickstart gui/$UID/$label\$"

# 4. prepare-restart landed late, within the bound: its answer did not come, the daemon answered
#    three more calls and ended. No job is restarted.
world late "$exe_bare" running - late=3
installed bare
blocks example bare
expected late calls <<END
wm prepare-restart
$(times 25 "wm status")
$PR
$K
wm status
$BK
END
state late daemon new
silent late "is still there|launchd was asked to restart"

# 5. The previous daemon answered no call within the bound and holds the job: launchd ends it and
#    starts this one, once, hard.
world busy "$exe_bare" running - busy
installed bare
blocks example bare
expected busy calls <<END
wm prepare-restart
$(times 13 "wm status")
$PR
$KK
$(times 2 "wm status")
$BK
END
state busy daemon new
state busy job running
says busy "wm: the daemon did not end; launchd restarts its job"
silent busy "launchd was asked to restart|no daemon"

# 6. The previous daemon was started by hand: no job holds it, it is left alone and said, and the
#    job's daemon cannot take the lock. The switch does not fail.
world byhand "$exe_bare" - - stuck byhand
installed bare
blocks example bare
expected byhand calls <<END
wm prepare-restart
$(times 13 "wm status")
$PR
$(times 20 "wm status")
$PR
launchctl bootstrap gui/$UID $W/home/Library/LaunchAgents/$label.plist
$(times 20 "wm status")
$KK
$(times 21 "wm status")
$BK
END
state byhand daemon previous
state byhand job stopped
says byhand "wm: the daemon of the previous generation is still there \($exe_bare answers; this generation's binary is '$exe_example'\), and no job named $label holds it. Stop it, then run: launchctl kickstart gui/$UID/$label"
says byhand "wm: no daemon of this generation answers after gui/$UID/$label was started \($exe_bare answers\)"
expected byhand events <<END
$(times 2 "new daemon: primary daemon already running; exiting")
END

# 6b. The job is loaded, but the daemon that answers is not its process: launchd's restart does not
#     end it. The block says so, with what answers; the job's daemon cannot take the lock.
world survives "$exe_bare" running - stuck byhand
installed bare
blocks example bare
expected survives calls <<END
wm prepare-restart
$(times 13 "wm status")
$PR
$KK
$(times 12 "wm status")
$(times 20 "wm status")
$PR
$K
$(times 20 "wm status")
$KK
$(times 21 "wm status")
$BK
END
state survives daemon previous
state survives job stopped
says survives "wm: launchd was asked to restart $label; $exe_bare answers that is not this generation's binary \('$exe_example'\)"
says survives "wm: no daemon of this generation answers after gui/$UID/$label was started \($exe_bare answers\)"
expected survives events <<END
$(times 3 "new daemon: primary daemon already running; exiting")
END

# 7. A first install: nothing ran before, Home Manager bootstraps both jobs, the start finds them.
world first-install - - -
blocks example
expected first-install calls <<END
wm prepare-restart
$(times 3 "wm status")
$BK
END
expected first-install hm <<END
$(plist "$bar")
$(plist "$label")
END
state first-install daemon new
state first-install bar running

# 8. The new daemon cannot start: the start asks, kicks, kicks hard, asks again, and says what it
#    saw and what to run. The bar is restarted all the same.
world nothing-comes-up - - - fails
blocks example
expected nothing-comes-up calls <<END
wm prepare-restart
$(times 22 "wm status")
$PR
$K
$(times 20 "wm status")
$KK
$(times 21 "wm status")
$BK
END
state nothing-comes-up daemon none
says nothing-comes-up "wm: no daemon of this generation answers after gui/$UID/$label was started \(nothing answers\)"
says nothing-comes-up "run: launchctl kickstart -k gui/$UID/$label"

# 9. The start block alone, over a home without a bar job: a generation from before this module left
#    no variable behind, and a daemon of this build answers. Nothing is kicked.
world start-alone "$exe_bare" running -
blocks bare - alone
expected start-alone calls <<END
wm status
END
state start-alone daemon previous
silent start-alone "launchctl"

# 10. The configuration alone changed: both builds report one path. A stuck daemon of the previous
#     generation is not mistaken for this one: the first wait wants the socket closed.
world same-build "$exe_example" running running stuck
installed example
blocks configured example
expected same-build calls <<END
wm prepare-restart
$(times 13 "wm status")
$PR
$KK
$(times 2 "wm status")
$BK
END
state same-build daemon new
silent same-build "is still there|launchd was asked to restart|no daemon"

echo "activation check: $scenarios scenarios, $checks checks"
