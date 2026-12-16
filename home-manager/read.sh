#!/bin/bash
# One Home Manager activation package against the profile it must hold: the installed package, the
# accessibility host, the two jobs, the link of the legacy configuration path, the stamp and the
# order of the activation script. A failed check names the file. Arguments: the activation package,
# the package, the accessibility host, the configuration the package carries (or -), whether the
# selection has a bar job (true or false), the binary `wm status` names for this package, and the
# home's directory and its profile directory (under nix-darwin the profile is the user's under
# /etc/profiles; a Home Manager of its own puts it at ~/.nix-profile). The example user's are the
# default.
set -u
activation=$1 package=$2 hostPackage=$3 config=$4 bar=$5 executable=$6
home=''${7:-/Users/wm-example}
profile=''${8:-$home/.nix-profile}
checks=0
say() { checks=$((checks + 1)); echo "home manager check: $*"; }
fail() { echo "home manager check FAIL: $*" >&2; exit 1; }
label=org.nix-community.home
cli="$profile/bin/wm"
host="$home/Applications/Home Manager Apps/wm-accessibility-host.app/Contents/MacOS/wm-accessibility-host"

# The command launchd runs: Home Manager rewrites the arguments to a shell that waits for the store
# and execs the program, quoting an argument only when it has a character to protect.
command_of() {
  /usr/bin/plutil -extract ProgramArguments.2 raw -o - "$1" | tr -d "'"
}
has() {
  /usr/bin/plutil -convert json -o - "$1" | grep -q "$2"
}

[ -x "$activation/activate" ] || fail "$activation/activate is missing"
# home-path is a buildEnv: a directory one package fills is linked as a whole, so paths are
# compared where they resolve.
[ "$(readlink -f "$activation/home-path/bin/wm")" = "$package/bin/wm" ] \
  || fail "home-path/bin/wm resolves to $(readlink -f "$activation/home-path/bin/wm"), not $package/bin/wm"
say "home-path/bin/wm is the profile's package"
app="$activation/home-path/Applications/wm-accessibility-host.app"
[ "$(readlink -f "$app")" = "$hostPackage/Applications/wm-accessibility-host.app" ] \
  || fail "home-path/Applications/wm-accessibility-host.app resolves to $(readlink -f "$app"), not the host package's bundle"
say "home-path/Applications holds the accessibility host's bundle"

job="$activation/LaunchAgents/$label.wm.plist"
[ -e "$job" ] || fail "$job is missing"
daemon=$(command_of "$job")
[ "$daemon" = "/bin/wait4path /nix/store && exec $host $cli" ] || fail "$label.wm runs: $daemon"
say "$label.wm: the accessibility host execs and starts the home's wm as its child"
has "$job" '"RunAtLoad" *: *true' || fail "$label.wm.plist has RunAtLoad unset"
has "$job" '"SuccessfulExit" *: *false' || fail "$label.wm.plist restarts a successful exit"
say "$label.wm.plist: RunAtLoad, and a successful exit is not restarted"

barjob="$activation/LaunchAgents/$label.wm-bar.plist"
if [ "$bar" = true ]; then
  [ -e "$barjob" ] || fail "$barjob is missing for a selection with a bar half"
  [ "$(command_of "$barjob")" = "/bin/wait4path /nix/store && exec $cli bar" ] \
    || fail "$label.wm-bar runs: $(command_of "$barjob")"
  say "$label.wm-bar: the home's wm bar"
else
  [ ! -e "$barjob" ] || fail "$barjob exists for a selection with no bar half"
  say "no bar job for a selection with no bar half"
fi
[ ! -e "$activation/LaunchAgents/$label.mac-bar.plist" ] || fail "a bar job of another name is here"
say "no bar job of another name"

link="$activation/home-files/.config/mac-overflow-overview/config.toml"
if [ "$config" = - ]; then
  [ ! -e "$link" ] || fail "$link exists beside a package without a configuration"
  say "no file at the legacy path beside a package without a configuration"
else
  [ -L "$link" ] || fail "$link is not a link"
  [ "$(readlink "$link")" = "$package/share/wm/config.toml" ] \
    || fail "$link is $(readlink "$link"), not the package's share/wm/config.toml"
  cmp -s "$link" "$config" || fail "$link differs from the rendered configuration"
  say "the legacy path links the configuration the package carries"
fi

# The generation's stamp: what the next activation compares with the one before it.
stamp="$activation/wm.stamp"
[ "$(cat "$stamp")" = "package $package
executable $executable
host $hostPackage" ] || fail "wm.stamp is: $(tr '\n' ' ' < "$stamp")"
say "wm.stamp names the package, its binary and the host"

# The activation script: the handover ends the previous daemon before Home Manager touches the
# jobs, and the start verifies this one after.
line_of() { grep -n "^_iNote \"Activating %s\" \"$1\"\$" "$activation/activate" | cut -d: -f1; }
handover=$(line_of wmHandover); agents=$(line_of setupLaunchAgents); start=$(line_of wmStart)
[ -n "$handover" ] && [ "$handover" -lt "$agents" ] && [ "$agents" -lt "$start" ] \
  || fail "the activation script orders wmHandover ($handover), setupLaunchAgents ($agents), wmStart ($start)"
say "the activation script: wmHandover before setupLaunchAgents, wmStart after"
echo "home manager check: $checks checks"
exit 0
