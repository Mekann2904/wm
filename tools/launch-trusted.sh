#!/bin/sh
# Runs a command with the daemon's Accessibility and Screen Capture grants. A transient launchd
# agent starts wm-accessibility-host, the app that holds both grants, and the host starts a
# wrapper that runs the command: the daemon's own launch path, with another program at its end.
#
#   launch-trusted.sh start DIR COMMAND [ARG...]   starts and returns at once
#   launch-trusted.sh wait DIR [SECONDS]           waits for the command, prints its output
#   launch-trusted.sh run COMMAND [ARG...]         start into a fresh directory, then wait
#
# DIR holds out.log, rc and the agent's plist. The exit status is the command's.
set -u
host="$HOME/Applications/Home Manager Apps/wm-accessibility-host.app/Contents/MacOS/wm-accessibility-host"
domain="gui/$(id -u)"

start() {
    dir=$1
    shift
    label="wm.trusted.$(basename "$dir")"
    mkdir -p "$dir"
    quoted=
    for argument in "$@"; do
        quoted="$quoted '$(printf '%s' "$argument" | sed "s/'/'\\\\''/g")'"
    done
    cat > "$dir/run.sh" <<EOF
#!/bin/sh
echo \$\$ > "$dir/pid"
$quoted > "$dir/out.log" 2>&1 < /dev/null
echo \$? > "$dir/rc"
EOF
    chmod 700 "$dir/run.sh"
    cat > "$dir/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$host</string><string>$dir/run.sh</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
EOF
    launchctl bootout "$domain/$label" 2>/dev/null
    rm -f "$dir/rc" "$dir/out.log"
    launchctl bootstrap "$domain" "$dir/agent.plist" || return 1
}

waitfor() {
    dir=$1
    limit=${2:-300}
    label="wm.trusted.$(basename "$dir")"
    waited=0
    while [ ! -f "$dir/rc" ]; do
        sleep 0.5
        waited=$((waited + 1))
        if [ "$waited" -gt $((limit * 2)) ]; then
            launchctl bootout "$domain/$label" 2>/dev/null
            echo "launch-trusted: timed out after ${limit}s" >&2
            return 124
        fi
    done
    launchctl bootout "$domain/$label" 2>/dev/null
    cat "$dir/out.log"
    return "$(cat "$dir/rc")"
}

case "${1:-}" in
    start) shift; start "$@" ;;
    wait) shift; waitfor "$@" ;;
    run)
        shift
        dir=$(mktemp -d /tmp/wm-trusted.XXXXXX)
        start "$dir" "$@" && waitfor "$dir" "${WM_TRUSTED_TIMEOUT:-300}"
        ;;
    *)
        sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2
        exit 2
        ;;
esac
