#!/usr/bin/env bash
set -euo pipefail

cli=${WM_CLI:-wm}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime pan bleed test requires wm on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime pan bleed test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

if ! "$cli" status >/dev/null 2>&1; then
  echo "runtime pan bleed test requires a running daemon" >&2
  exit 2
fi

requested_monitor=
if [[ $# -eq 2 && ${1:-} == --monitor ]]; then
  requested_monitor=$2
elif [[ $# -ne 0 ]]; then
  echo "usage: $0 [--monitor DISPLAY_ID]" >&2
  exit 2
fi
[[ -z "$requested_monitor" || "$requested_monitor" =~ ^[0-9]+$ ]] || {
  echo "--monitor expects a display id (got $requested_monitor)" >&2
  exit 2
}

selected_monitor=$("$cli" status | python3 -c '
import json, sys
x = json.load(sys.stdin)
monitors = x["monitors"]
want = sys.argv[1]
if want:
    if int(want) not in [m["id"] for m in monitors]:
        print("monitor " + want + " is not connected: " + " ".join(str(m["id"]) for m in monitors), file=sys.stderr)
        sys.exit(2)
    print(int(want))
else:
    focused = x.get("focusedWindow")
    owner = next((m["id"] for m in monitors for w in m["workspaces"] for c in w["columns"] + [[i] for i in w["floating"]] if focused in c), None)
    print(owner if owner is not None else monitors[0]["id"])
' "$requested_monitor")

if ! "$cli" status | python3 -c '
import json, sys
x = json.load(sys.stdin)
monitor = next(m for m in x["monitors"] if m["id"] == int(sys.argv[1]))
active = next(w for w in monitor["workspaces"] if w["active"])
sys.exit(0 if len(active["columns"]) > monitor["visibleColumns"] else 2)
' "$selected_monitor"; then
  echo "runtime pan bleed test requires more columns than visible on monitor $selected_monitor" >&2
  exit 2
fi

tmp=$(mktemp -d)
pointer=
cleanup() {
  if [[ -n "$pointer" ]]; then
    warp_pointer $pointer
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

warp_pointer() {
  POINTER_X=$1 POINTER_Y=$2 swift -e 'import CoreGraphics; import Foundation
let env = ProcessInfo.processInfo.environment
let point = CGPoint(x: Double(env["POINTER_X"]!)!, y: Double(env["POINTER_Y"]!)!)
let warp = CGWarpMouseCursorPosition(point)
let associate = CGAssociateMouseAndMouseCursorPosition(1)
if warp != .success || associate != .success {
  FileHandle.standardError.write(Data("pointer warp to \(point) returned warp=\(warp.rawValue) associate=\(associate.rawValue)\n".utf8))
}' >/dev/null 2>&1 || true
}

read -r pointer_x pointer_y < <(swift -e 'import CoreGraphics; let p = CGEvent(source: nil)?.location ?? .zero; print("\(p.x) \(p.y)")')
pin=$("$cli" status | POINTER_X=$pointer_x POINTER_Y=$pointer_y python3 -c '
import json, os, sys
x = json.load(sys.stdin)
a = next(m for m in x["monitors"] if m["id"] == int(sys.argv[1]))["workArea"]
px, py = float(os.environ["POINTER_X"]), float(os.environ["POINTER_Y"])
if a["x"] <= px < a["x"] + a["width"] and a["y"] <= py < a["y"] + a["height"]:
    print("here")
else:
    print(a["x"] + a["width"] / 2, a["y"] + a["height"] / 2)
' "$selected_monitor")
if [[ "$pin" != here ]]; then
  pointer="$pointer_x $pointer_y"
  warp_pointer $pin
fi

swiftc -O "$(dirname "$0")/pan-bleed.swift" -o "$tmp/pan-bleed"

pass=1
for direction in +1 -1; do
  "$tmp/pan-bleed" 2 >"$tmp/bleed-$direction.log" &
  poller=$!
  sleep 0.4
  "$cli" pan "$direction"
  wait "$poller" || true
  echo "wm pan $direction:"
  cat "$tmp/bleed-$direction.log"
  if grep -q '^BLEED' "$tmp/bleed-$direction.log"; then pass=0; fi
done

if (( pass )); then
  echo "runtime pan bleed test passed on monitor $selected_monitor"
  exit 0
fi
exit 1
