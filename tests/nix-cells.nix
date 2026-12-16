# The two selections the default cells never build. The daemon cell has no plugin with a bar half
# and barHost = false: no status-bar host is linked, by the symbols of its binary. The idle cell has
# the host and no bar half: `wm bar` has nothing to show and exits at once with the one line, before
# the lock, the configuration and NSApplication. Each cell's check phase says so as it builds; this
# derivation holds both facts once per revision, by the binaries. The derivation's own timeout ends a
# bar that does not exit: there is no watchdog here.
{ pkgs, daemon, idle }:
pkgs.runCommand "wm-cells-check" { nativeBuildInputs = [ pkgs.binutils ]; } ''
  home=$(mktemp -d)
  # The symbols go to a file first: under pipefail a grep -q that stops reading fails its pipeline.
  strings ${daemon}/bin/wm > daemon.strings
  strings ${idle}/bin/wm > idle.strings
  if grep -q 'BarController' daemon.strings; then
    echo "cells: the daemon cell links the status-bar host (BarController)" >&2
    exit 1
  fi
  if ! grep -q 'BarController' idle.strings; then
    echo "cells: the idle cell links no status-bar host (BarController)" >&2
    exit 1
  fi
  status=0
  CFFIXED_USER_HOME=$home ${idle}/bin/wm bar > bar.out 2> bar.err || status=$?
  line='[wm] bar: no linked plugin has a bar half; exiting'
  if [ "$status" != 0 ] || [ -s bar.out ] || [ "$(cat bar.err)" != "$line" ]; then
    echo "cells: wm bar of the idle cell exits $status; stdout and stderr:" >&2
    head -5 bar.out bar.err >&2
    exit 1
  fi
  echo "cells: the daemon cell links no status-bar host; the idle cell links it, and its wm bar exits 0 at once with the one line" > "$out"
''
