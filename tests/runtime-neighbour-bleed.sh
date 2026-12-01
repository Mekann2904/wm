#!/usr/bin/env bash
set -euo pipefail

cli=${WM_CLI:-wm}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime neighbour bleed test requires wm on PATH" >&2
  exit 2
fi
command -v kitty >/dev/null 2>&1 || { echo "runtime neighbour bleed test requires kitty" >&2; exit 2; }

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 0)
if (( locked )); then
  echo "runtime neighbour bleed test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

if ! "$cli" status >/dev/null 2>&1; then
  echo "runtime neighbour bleed test requires a running daemon" >&2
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

monitor_json() {
  "$cli" status | python3 -c '
import json, sys
x = json.load(sys.stdin)
monitors = x["monitors"]
want = sys.argv[1]
if want:
    if int(want) not in [m["id"] for m in monitors]:
        print("monitor " + want + " is not connected: " + " ".join(str(m["id"]) for m in monitors), file=sys.stderr)
        sys.exit(2)
    m = next(m for m in monitors if m["id"] == int(want))
else:
    focused = x.get("focusedWindow")
    owner = next((m["id"] for m in monitors for w in m["workspaces"] for c in w["columns"] + [[i] for i in w["floating"]] if focused in c), None)
    m = next(m for m in monitors if m["id"] == (owner if owner is not None else monitors[0]["id"]))
print(json.dumps(m))
' "$requested_monitor"
}
monitor=$(monitor_json) || exit 2
selected_monitor=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["id"])' "$monitor")
others=$("$cli" status | python3 -c 'import json, sys; print(len(json.load(sys.stdin)["monitors"]) - 1)')
if (( others < 1 )); then
  echo "runtime neighbour bleed test requires another display beside monitor $selected_monitor" >&2
  exit 2
fi

read -r centre_x centre_y visible orig_ws <<<"$(python3 -c '
import json, sys
m = json.loads(sys.argv[1])
a = m["workArea"]
active = next(w["id"] for w in m["workspaces"] if w["active"])
print(a["x"] + a["width"] / 2, a["y"] + a["height"] / 2, m["visibleColumns"], active)
' "$monitor")"
edge_x=$(python3 -c 'import json, sys; a = json.loads(sys.argv[1])["workArea"]; print(a["x"] + a["width"] - 24)' "$monitor")
own="$centre_x,$centre_y"

active_ws() { python3 -c 'import json, sys; m = json.loads(sys.argv[1]); print(next(w["id"] for w in m["workspaces"] if w["active"]))' "$(monitor_json)"; }
active_columns() { python3 -c 'import json, sys; m = json.loads(sys.argv[1]); w = next(w for w in m["workspaces"] if w["active"]); print(json.dumps(w["columns"]))' "$(monitor_json)"; }
all_window_ids() { "$cli" status | python3 -c '
import json, sys
m = next(m for m in json.load(sys.stdin)["monitors"] if m["id"] == int(sys.argv[1]))
print(",".join(str(i) for w in m["workspaces"] if str(w["id"]) in sys.argv[2:] for c in w["columns"] + [[i] for i in w["floating"]] for i in c))
' "$selected_monitor" "$scratch" "$scratch2"; }
scratch_workspaces() { python3 -c 'import json, sys; m = json.loads(sys.argv[1]); print(" ".join(str(w["id"]) for w in m["workspaces"]))' "$(monitor_json)"; }

tmp=$(mktemp -d)
pointer=
orig_restored=
cleanup() {
  if [[ -z "$orig_restored" ]]; then
    "$cli" workspace "$orig_ws" --monitor "$selected_monitor" >/dev/null 2>&1 || true
  fi
  "$cli" columns "$visible" --monitor "$selected_monitor" >/dev/null 2>&1 || true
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
pointer="$pointer_x $pointer_y"

swiftc -O "$(dirname "$0")/pan-bleed.swift" -o "$tmp/pan-bleed"

pass=1
declare -a report=()
run_polled() {
  local label=$1 rc=0
  shift
  "$tmp/pan-bleed" 2 --own "$own" >"$tmp/bleed.log" &
  local poller=$!
  sleep 0.3
  "$@"
  wait "$poller" || rc=$?
  if (( rc > 1 )); then
    echo "poller failed for $label (exit $rc)" >&2
    exit 2
  fi
  local line
  line=$(grep '^BLEED' "$tmp/bleed.log" | head -3 || true)
  if [[ -n "$line" ]]; then
    pass=0
    report+=("BLEED  $label: $line")
  else
    report+=("ok     $label")
  fi
}
check_frames() {
  local label=$1 ids=$2
  local line rc=0
  "$tmp/pan-bleed" --frames "$ids" --own "$own" >"$tmp/bleed.log" || rc=$?
  if (( rc > 1 )); then
    echo "frame check failed for $label (exit $rc)" >&2
    exit 2
  fi
  line=$(grep '^BLEED' "$tmp/bleed.log" | head -3 || true)
  if [[ -n "$line" ]]; then
    pass=0
    report+=("BLEED  $label (frames at rest): $line")
  else
    report+=("ok     $label (frames at rest)")
  fi
}

scratch=$(( $(scratch_workspaces | tr ' ' '\n' | sort -n | tail -1) + 1 ))
scratch2=$(( scratch + 1 ))
warp_pointer "$centre_x" "$centre_y"
"$cli" workspace "$scratch" --monitor "$selected_monitor" >/dev/null
sleep 1

"$cli" columns 2 --monitor "$selected_monitor" >/dev/null
count=3
for _ in $(seq 1 "$count"); do
  warp_pointer "$edge_x" "$centre_y"
  before=$(python3 -c 'import json, sys; print(len(json.loads(sys.argv[1])))' "$(active_columns)")
  open -na kitty
  for _ in $(seq 1 30); do
    sleep 0.2
    after=$(python3 -c 'import json, sys; print(len(json.loads(sys.argv[1])))' "$(active_columns)" 2>/dev/null || echo "$before")
    if (( after > before )); then break; fi
  done
done
warp_pointer "$centre_x" "$centre_y"
sleep 1
if (( $(python3 -c 'import json, sys; print(len(json.loads(sys.argv[1])))' "$(active_columns)") < count )); then
  echo "runtime neighbour bleed test could not open $count columns on monitor $selected_monitor" >&2
  exit 2
fi
first=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])[0][0])' "$(active_columns)")
"$cli" focus "$first" >/dev/null
sleep 0.5

run_polled "pan +1" "$cli" pan +1
sleep 0.8
run_polled "pan -1" "$cli" pan -1
sleep 0.8
for trial in 1 2 3 4; do
  run_polled "columns 2 → 3 ($trial)" "$cli" columns 3 --monitor "$selected_monitor"
  check_frames "columns 3 ($trial)" "$(all_window_ids)"
  run_polled "columns 3 → 2 ($trial)" "$cli" columns 2 --monitor "$selected_monitor"
done
"$cli" focus "$first" >/dev/null
sleep 0.4
run_polled "move right (swap columns)" "$cli" move right
sleep 0.8
run_polled "move left (swap back)" "$cli" move left
sleep 0.8
run_polled "move-node-to-workspace $scratch2 (window leaves)" "$cli" move-node-to-workspace "$scratch2"
sleep 0.8
check_frames "after a window left" "$(all_window_ids)"
run_polled "workspace $scratch2 (switch to it)" "$cli" workspace "$scratch2" --monitor "$selected_monitor"
sleep 0.8
check_frames "after the switch" "$(all_window_ids)"
run_polled "workspace $scratch (switch back)" "$cli" workspace "$scratch" --monitor "$selected_monitor"
sleep 0.8
check_frames "after switching back" "$(all_window_ids)"
"$cli" workspace "$scratch2" --monitor "$selected_monitor" >/dev/null
sleep 1
run_polled "move-node-to-workspace $scratch (window returns)" "$cli" move-node-to-workspace "$scratch" --follow
sleep 0.8
check_frames "after the window returned" "$(all_window_ids)"
second=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])[1][0])' "$(active_columns)")
"$cli" focus "$second" >/dev/null
sleep 0.4
run_polled "close (column collapses)" "$cli" close
sleep 1
check_frames "after a close" "$(all_window_ids)"
warp_pointer "$edge_x" "$centre_y"
run_polled "open (new column)" open -na kitty
warp_pointer "$centre_x" "$centre_y"
sleep 1.5
check_frames "after an open" "$(all_window_ids)"
run_polled "panel toggle" "$cli" panel toggle
run_polled "panel toggle (back)" "$cli" panel toggle
if "$cli" status | python3 -c 'import json, sys; sys.exit(not json.load(sys.stdin)["screenCaptureAuthorized"])'; then
  run_polled "overview toggle" "$cli" overview toggle
  sleep 1
  run_polled "overview toggle (back)" "$cli" overview toggle
  sleep 1
else
  report+=("skip   overview toggle (unavailable)")
fi
run_polled "focus right" "$cli" focus right
run_polled "focus left" "$cli" focus left

if [[ "$(active_ws)" != "$scratch" ]]; then
  echo "runtime neighbour bleed test lost workspace $scratch on monitor $selected_monitor (active: $(active_ws)); cleaning up what it can" >&2
fi
for _ in $(seq 1 "$(( count + 2 ))"); do
  case "$(active_ws)" in "$scratch"|"$scratch2") ;; *) break ;; esac
  ids=($(python3 -c 'import json, sys; print(" ".join(str(i) for c in json.loads(sys.argv[1]) for i in c))' "$(active_columns)"))
  (( ${#ids[@]} )) || break
  "$cli" focus "${ids[0]}" >/dev/null 2>&1 || break
  sleep 0.3
  [[ "$("$cli" status | python3 -c 'import json, sys; print(json.load(sys.stdin).get("focusedWindow"))')" == "${ids[0]}" ]] || break
  "$cli" close >/dev/null 2>&1 || true
  sleep 0.8
done
"$cli" workspace "$orig_ws" --monitor "$selected_monitor" >/dev/null
orig_restored=1
sleep 0.8

printf '%s\n' "${report[@]}"
if (( pass )); then
  echo "runtime neighbour bleed test passed on monitor $selected_monitor"
  exit 0
fi
exit 1
