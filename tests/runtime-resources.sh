#!/usr/bin/env bash
# Real machine, a running daemon that reports registrations (wm 19ea49c or later): observers are
# registered while the daemon runs, streams exist only while the overview is open, and a stop
# leaves nothing registered. Start it by hand; it restarts the daemon twice, as runtime-restart.sh does once.
set -euo pipefail

cli=${WM_CLI:-wm}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime resources test requires wm on PATH" >&2
  exit 2
fi
locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 0)
if (( locked )); then
  echo "runtime resources test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi
if ! "$cli" status >/dev/null 2>&1; then
  echo "runtime resources test requires a running daemon" >&2
  exit 2
fi

# Prints "<observers> <streams>", or "none" for a daemon that reports no registrations.
counts() {
  "$cli" status | python3 -c '
import json, sys
x = json.load(sys.stdin)
r = x.get("registrations")
print("none" if r is None else "%d %d" % (r["observers"], r["streams"]))
'
}
streams_of() { local line=$1; echo "${line#* }"; }

# Waits up to four seconds for the stream count to satisfy a comparison.
wait_streams() {
  local what=$1 op=$2 want=$3 line streams
  for _ in $(seq 1 40); do
    line=$(counts); streams=$(streams_of "$line")
    if (( streams op want )); then
      echo "runtime resources: $what -> observers/stream $line"
      return 0
    fi
    sleep 0.1
  done
  echo "runtime resources test: $what never showed streams $op $want (last: $line)" >&2
  return 1
}

idle=$(counts)
if [[ "$idle" == none ]]; then
  echo "runtime resources test requires a daemon that reports registrations (wm 19ea49c or later)" >&2
  exit 2
fi
if (( ${idle% *} <= 0 )); then
  echo "runtime resources test: no observer registered while the daemon runs ($idle)" >&2
  exit 1
fi
if (( $(streams_of "$idle") != 0 )); then
  echo "runtime resources test: streams live with the overview closed ($idle)" >&2
  exit 1
fi
echo "runtime resources: idle -> observers/stream $idle"

if "$cli" overview toggle </dev/null >/dev/null 2>&1; then
  wait_streams "an open overview" -gt 0 || { "$cli" overview toggle >/dev/null 2>&1 || true; exit 1; }
  "$cli" overview toggle >/dev/null 2>&1
  wait_streams "a closed overview" -eq 0 || exit 1
else
  echo "runtime resources: skip the overview (its command is unavailable)"
fi

# The daemon that exits writes its counts on its stderr. The first restart hands the daemon to
# this script, whose stderr is a file; the second stop is read from it.
log="${TMPDIR:-/tmp}/wm-runtime-resources-$$.log"
restart_daemon() {
  "$cli" prepare-restart >/dev/null
  for _ in $(seq 1 40); do
    if ! "$cli" status >/dev/null 2>&1; then break; fi
    sleep 0.1
  done
  if "$cli" status >/dev/null 2>&1; then
    echo "daemon did not exit after prepare-restart" >&2
    exit 1
  fi
  nohup "$cli" daemon "$@" >/dev/null 2>&1 &
  for _ in $(seq 1 40); do
    if "$cli" status >/dev/null 2>&1; then break; fi
    sleep 0.25
  done
  if ! "$cli" status >/dev/null 2>&1; then
    echo "daemon did not come back after restart" >&2
    exit 1
  fi
}
restart_daemon 2>"$log"
restart_daemon 2>/dev/null

if ! grep -qF '[wm] stopped: observers=0 streams=0' "$log"; then
  echo "runtime resources test: the daemon that stopped did not write that nothing is registered:" >&2
  grep -F '[wm] stopped' "$log" >&2 || true
  rm -f "$log"
  exit 1
fi
if grep -qF 'still registered' "$log"; then
  echo "runtime resources test: a stop left something registered:" >&2
  grep -F 'still registered' "$log" >&2
  rm -f "$log"
  exit 1
fi
rm -f "$log"
after=$(counts)
if (( ${after% *} <= 0 )); then
  echo "runtime resources test: the restarted daemon registered no observer ($after)" >&2
  exit 1
fi
echo "runtime resources test passed (idle $idle, after the restarts $after, a stop left nothing registered)"
