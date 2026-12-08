#!/usr/bin/env bash
set -euo pipefail

# One drag, measured: how far the active-border ring sits behind the window it
# rings, and whether the gap is a delay or a starved position source.
#
# Posts a synthetic drag when this shell is allowed to control the pointer.
# Otherwise it waits for a drag by hand: start it, then drag the focused window.

cli=${WM_CLI:-wm}
command -v "$cli" >/dev/null 2>&1 || { echo "ring drag capture requires wm on PATH" >&2; exit 2; }
"$cli" status >/dev/null 2>&1 || { echo "ring drag capture requires a running daemon" >&2; exit 2; }

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
(( locked == 0 )) || { echo "ring drag capture requires an unlocked screen" >&2; exit 2; }

seconds=6
window_id=
hand=0
direction=right
while [[ $# -gt 0 ]]; do
  case $1 in
    --seconds) seconds=${2:-}; shift 2 ;;
    --window) window_id=${2:-}; shift 2 ;;
    --hand) hand=1; shift ;;
    --direction) direction=${2:-}; shift 2 ;;
    *) echo "usage: $0 [--seconds N] [--window ID] [--hand]" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
out=${TMPDIR:-/tmp}/ring-drag-capture.txt

daemon_path=$("$cli" status | python3 -c 'import json,sys; print(json.load(sys.stdin).get("executablePath",""))')
[[ -n "$daemon_path" ]] || { echo "status carries no executablePath" >&2; exit 2; }
# status reports the binary the wrapper resolved to, while the process keeps the
# wrapper's path in its command line, so match the daemon argument as well.
ring_pid=$(pgrep -f 'wm daemon$' | head -1 || true)
[[ -n "$ring_pid" ]] || ring_pid=$(pgrep -f "$daemon_path" | head -1 || true)
[[ -n "$ring_pid" ]] || { echo "cannot find the daemon process for $daemon_path" >&2; exit 2; }

trusted=$(swift -e 'import ApplicationServices; print(AXIsProcessTrusted())' 2>/dev/null || echo false)

# A hand picks its own window, so it is left unpinned: the tool reports the window
# whose origin travelled furthest. A synthetic drag needs the id it starts on.
if [[ -z "$window_id" ]] && { (( ! hand )) && [[ "$trusted" == "true" ]]; }; then
  window_id=$("$cli" status | python3 -c 'import json,sys; print(json.load(sys.stdin).get("focusedWindow",""))')
  [[ -n "$window_id" ]] || { echo "no focused window to drag; pass --window ID" >&2; exit 2; }
fi

echo "ring pid $ring_pid, window ${window_id:-any}, ${seconds}s, capturing to $out"
if (( hand )) || [[ "$trusted" != "true" ]]; then
  echo "drag a window by hand for the whole window"
  args=(--seconds "$seconds" --ring-pid "$ring_pid" --out "$out")
  [[ -n "$window_id" ]] && args+=(--window "$window_id")
  swift "$root/tests/ring-drag-capture.swift" "${args[@]}"
else
  swift "$root/tests/ring-drag-capture.swift" --seconds "$((seconds + 1))" --ring-pid "$ring_pid" --window "$window_id" --out "$out" &
  sampler=$!
  sleep 1
  swift "$root/tests/ring-drag-capture.swift" --post-drag --window "$window_id" --seconds "$seconds" --direction "$direction"
  wait "$sampler"
fi
