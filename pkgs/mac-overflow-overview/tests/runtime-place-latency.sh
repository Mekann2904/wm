#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
kitten_bin=$(command -v kitten || true)
command -v "$cli" >/dev/null 2>&1 || { echo "runtime test requires mac-overflow-overview on PATH" >&2; exit 2; }
[[ -n "$kitten_bin" ]] || { echo "runtime test requires kitten" >&2; exit 2; }
kitten @ ls >/dev/null 2>&1 || { echo "runtime test requires kitty remote control" >&2; exit 2; }
cli=$(command -v "$cli")

expected_daemon=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$cli")
running_daemon=$("$cli" status | python3 -c 'import json,sys; print(json.load(sys.stdin).get("executablePath", ""))')
[[ "$running_daemon" == "$expected_daemon" ]] || {
  echo "runtime test requires daemon $expected_daemon (running: ${running_daemon:-unknown}); activate/restart this build first" >&2
  exit 2
}

budget_ms=${TILING_MS:-100}
delivery_deadline_ms=${DELIVERY_DEADLINE_MS:-3000}
locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
(( locked == 0 )) || { echo "runtime test requires an unlocked screen" >&2; exit 2; }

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
import json,sys
monitors=json.load(sys.stdin)["monitors"]; want=sys.argv[1]
if want:
    if int(want) not in [m["id"] for m in monitors]:
        print("monitor " + want + " is not connected: " + " ".join(str(m["id"]) for m in monitors), file=sys.stderr); sys.exit(2)
    print(next(m["id"] for m in monitors if m["id"] == int(want)))
elif len(monitors) == 1:
    print(monitors[0]["id"])
else:
    print("pass --monitor DISPLAY_ID on a multi-monitor session: " + " ".join(str(m["id"]) for m in monitors), file=sys.stderr); sys.exit(2)
' "$requested_monitor")

work=$(mktemp -d)
touch "$work/kitty-ids" "$work/cg-ids"
cleanup() {
  if [[ -s "$work/original-workspace" ]]; then
    "$cli" workspace "$(<"$work/original-workspace")" --monitor "$selected_monitor" >/dev/null 2>&1 || true
  fi
  if [[ -s "$work/original-columns" ]]; then
    "$cli" columns "$(<"$work/original-columns")" --monitor "$selected_monitor" >/dev/null 2>&1 || true
  fi
  if [[ -s "$work/kitty-ids" ]]; then
    while read -r id; do
      [[ "$id" =~ ^[0-9]+$ ]] && kitten @ close-window --match "id:$id" >/dev/null 2>&1 || true
    done <"$work/kitty-ids"
  fi
  if [[ -s "$work/pointer" ]]; then
    read -r restore_x restore_y <"$work/pointer"
    warp_pointer "$restore_x" "$restore_y" || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

swiftc -O "$(dirname "$0")/RuntimeLatencyMonitor.swift" -framework CoreGraphics -o "$work/monitor"

status_query() {
  local operation=$1; shift
  "$cli" status | python3 -c '
import json,sys
op=sys.argv[1]; args=sys.argv[2:]; x=json.load(sys.stdin)
workspaces=[(m,w) for m in x["monitors"] for w in m["workspaces"]]
if op == "visible": print(next(m["visibleColumns"] for m in x["monitors"] if str(m["id"]) == args[0]))
elif op == "pin-point":
    m=next(m for m in x["monitors"] if str(m["id"]) == args[0]); a=m["workArea"]
    print(a["x"] + a["width"] / 2, a["y"] + a["height"] / 2)
elif op == "monitor-of":
    wanted=int(args[0]); print(next(m["id"] for m,w in workspaces if wanted in {i for c in w["columns"] for i in c}))
elif op == "max-workspace":
    monitor=args[0]; print(max((w["id"] for m,w in workspaces if str(m["id"])==monitor), default=0))
elif op == "workspace-of":
    wanted=int(args[0]); print(next(w["id"] for _,w in workspaces if wanted in {i for c in w["columns"] for i in c}))
elif op in {"ids-in", "columns-in", "layout-in", "viewport-in", "move-plan"}:
    monitor=args[0]; wanted=int(args[1]); w=next(w for m,w in workspaces if str(m["id"])==monitor and w["id"]==wanted)
    if op == "ids-in": print(",".join(map(str,sorted(i for c in w["columns"] for i in c))))
    elif op == "columns-in": print(len(w["columns"]))
    elif op == "layout-in": print(w["columns"])
    elif op == "viewport-in": print(int(w["viewport"]))
    else:
        columns=w["columns"]
        for ci,column in enumerate(columns):
            if len(column)>1:
                si=0; print(column[si], "down", "up"); break
            if len(columns)>1:
                print(column[0], "right" if ci==0 else "left", "left" if ci==0 else "right"); break
        else: print(0, "none", "none")
' "$operation" "$@"
}

pointer_location() {
  swift -e 'import CoreGraphics; let p = CGEvent(source: nil)?.location ?? .zero; print("\(p.x) \(p.y)")'
}

warp_pointer() {
  POINTER_X=$1 POINTER_Y=$2 swift -e 'import CoreGraphics; import Foundation
let env = ProcessInfo.processInfo.environment
let point = CGPoint(x: Double(env["POINTER_X"]!)!, y: Double(env["POINTER_Y"]!)!)
let warp = CGWarpMouseCursorPosition(point)
let associate = CGAssociateMouseAndMouseCursorPosition(1)
if warp != .success || associate != .success {
  FileHandle.standardError.write(Data("pointer warp to \(point) returned warp=\(warp.rawValue) associate=\(associate.rawValue)\n".utf8))
}'
}

delivery_quiet() {
  local label=$1 ids=$2
  DELIVERY_LABEL=$label DELIVERY_IDS=$ids DELIVERY_DEADLINE_MS=$delivery_deadline_ms python3 - "$cli" <<'PY'
import json, os, subprocess, sys, time
cli = sys.argv[1]
ids = {int(i) for i in os.environ["DELIVERY_IDS"].split(",") if i}
deadline = time.monotonic() + int(os.environ["DELIVERY_DEADLINE_MS"]) / 1000
while True:
    reply = subprocess.run([cli, "status"], capture_output=True, text=True)
    if reply.returncode != 0:
        state = "status exited %d" % reply.returncode
    else:
        delivery = json.loads(reply.stdout).get("delivery") or {}
        missing = [key for key in ("settling", "outstanding", "unplaced", "gaveUp") if key not in delivery]
        if missing:
            print("%s status delivery lacks %s, so the running daemon is older than the status schema this script needs; restart the daemon on the current build" % (os.environ["DELIVERY_LABEL"], ", ".join(missing)), file=sys.stderr)
            sys.exit(1)
        outstanding = [w for w in delivery["outstanding"] if w["id"] in ids]
        unplaced = [w["id"] for w in delivery["unplaced"] if w["id"] in ids]
        gave_up = [w for w in delivery["gaveUp"] if w in ids]
        if gave_up:
            print("delivery gave up on %s" % ", ".join(str(i) for i in gave_up), file=sys.stderr)
            sys.exit(1)
        if delivery["settling"] is False and not outstanding and not unplaced:
            sys.exit(0)
        state = "settling=%s outstanding=[%s] unplaced=%s gaveUp=%s" % (
            delivery["settling"],
            ", ".join("%d:%s" % (w["id"], w["stage"]) for w in outstanding),
            unplaced, gave_up)
    if time.monotonic() >= deadline:
        print("%s delivery not quiet within %sms (%s)" % (os.environ["DELIVERY_LABEL"], os.environ["DELIVERY_DEADLINE_MS"], state), file=sys.stderr)
        sys.exit(1)
    time.sleep(0.02)
PY
}

pass=1
results=()
assert_measurement() {
  local label=$1 latency=$2 intermediate=$3 ids=$4
  (( latency <= budget_ms )) || { echo "$label latency ${latency}ms exceeds ${budget_ms}ms" >&2; pass=0; }
  (( intermediate == 0 )) || { echo "$label exposed $intermediate intermediate frame(s)" >&2; pass=0; }
  results+=("$label ${latency}ms/${intermediate}i")
  delivery_quiet "$label" "$ids" || pass=0
}

launch_fixture() {
  local output="$work/kitty-$RANDOM" line kind latency intermediate cg_id kitty_id
  line=$(TRIGGER_STDOUT_FILE="$output" "$work/monitor" open 2.5 "$kitten_bin" @ launch --type=os-window | head -1)
  read -r kind latency intermediate cg_id <<<"$line"
  [[ "$kind" == PLACE && "$latency" =~ ^[0-9]+$ && "$intermediate" =~ ^[0-9]+$ && "$cg_id" =~ ^[0-9]+$ ]] || {
    echo "open monitor failed: $line" >&2; exit 1;
  }
  kitty_id=$(<"$output")
  [[ "$kitty_id" =~ ^[0-9]+$ ]] || { echo "cannot identify kitty fixture" >&2; exit 2; }
  printf '%s\n' "$kitty_id" >>"$work/kitty-ids"
  printf '%s\n' "$cg_id" >>"$work/cg-ids"
  printf '%s %s %s\n' "$latency" "$intermediate" "$cg_id"
}

last_cg_id=
launch_and_assert() {
  local line latency intermediate
  line=$(launch_fixture)
  read -r latency intermediate last_cg_id <<<"$line"
  assert_measurement open "$latency" "$intermediate" "$last_cg_id"
}

measure_layout() {
  local label=$1; shift
  local ids line kind latency intermediate
  ids=$(status_query ids-in "$selected_monitor" "$fixture_workspace")
  line=$(MONITORED_WINDOW_IDS="$ids" EXPECT_VISUAL_CHANGE=1 "$work/monitor" layout 2.5 "$@" | head -1)
  read -r kind latency intermediate <<<"$line"
  [[ "$kind" == LAYOUT && "$latency" =~ ^[0-9]+$ && "$intermediate" =~ ^[0-9]+$ ]] || {
    echo "$label monitor failed: $line" >&2; pass=0; return;
  }
  assert_measurement "$label" "$latency" "$intermediate" "$ids"
}

read -r pointer_x pointer_y < <(pointer_location)
printf '%s %s\n' "$pointer_x" "$pointer_y" >"$work/pointer"
read -r pin_x pin_y < <(status_query pin-point "$selected_monitor")
warp_pointer "$pin_x" "$pin_y"

launch_and_assert
first_id=$last_cg_id
adopted_monitor=$(status_query monitor-of "$first_id")
[[ "$adopted_monitor" == "$selected_monitor" ]] || {
  echo "adopted the first fixture on monitor $adopted_monitor, expected $selected_monitor; the pointer pin did not take" >&2
  exit 2
}
original_workspace=$(status_query workspace-of "$first_id")
original_columns=$(status_query visible "$selected_monitor")
printf '%s\n' "$original_workspace" >"$work/original-workspace"
printf '%s\n' "$original_columns" >"$work/original-columns"
fixture_workspace=$(( $(status_query max-workspace "$selected_monitor") + 1 ))
"$cli" focus "$first_id" >/dev/null
"$cli" workspace "$fixture_workspace" --monitor "$selected_monitor" >/dev/null
kitten @ close-window --match "id:$(head -1 "$work/kitty-ids")" >/dev/null

for ((i=0; i<original_columns+1; i++)); do launch_and_assert; done
fixture_ids=$(status_query ids-in "$selected_monitor" "$fixture_workspace")
fixture_count=$(awk -F, '{print NF}' <<<"$fixture_ids")
(( fixture_count >= original_columns + 1 )) || { echo "fixture adoption incomplete" >&2; exit 1; }

target_columns=$(( original_columns == 2 ? 3 : 2 ))
measure_layout columns "$cli" columns "$target_columns" --monitor "$selected_monitor"
[[ $(status_query visible "$selected_monitor") == "$target_columns" ]] || { echo "columns model did not change" >&2; pass=0; }
measure_layout columns-restore "$cli" columns "$original_columns" --monitor "$selected_monitor"

read -r move_id move_direction move_reverse < <(status_query move-plan "$selected_monitor" "$fixture_workspace")
(( move_id != 0 )) || { echo "fixture has no directional move target" >&2; exit 1; }
"$cli" focus "$move_id" >/dev/null
layout_before=$(status_query layout-in "$selected_monitor" "$fixture_workspace")
measure_layout move "$cli" move "$move_direction"
layout_after=$(status_query layout-in "$selected_monitor" "$fixture_workspace")
[[ "$layout_after" != "$layout_before" ]] || { echo "move model did not change" >&2; pass=0; }
measure_layout move-restore "$cli" move "$move_reverse"
[[ $(status_query layout-in "$selected_monitor" "$fixture_workspace") == "$layout_before" ]] || { echo "move did not restore" >&2; pass=0; }

(( $(status_query columns-in "$selected_monitor" "$fixture_workspace") > original_columns )) || { echo "fixture did not create overflow" >&2; exit 1; }
viewport_before=$(status_query viewport-in "$selected_monitor" "$fixture_workspace")
if (( viewport_before > 0 )); then pan_direction=-1; pan_reverse=+1; else pan_direction=+1; pan_reverse=-1; fi
measure_layout pan "$cli" pan "$pan_direction"
[[ $(status_query viewport-in "$selected_monitor" "$fixture_workspace") != "$viewport_before" ]] || { echo "pan model did not change" >&2; pass=0; }
measure_layout pan-restore "$cli" pan "$pan_reverse"

cat >"$work/pan-burst" <<EOF
#!/bin/bash
"$cli" pan "$pan_direction"
"$cli" pan "$pan_direction"
"$cli" pan "$pan_reverse"
EOF
chmod +x "$work/pan-burst"
measure_layout pan-burst "$work/pan-burst"
"$cli" pan "$pan_reverse" >/dev/null

second_workspace=$(( fixture_workspace + 1 ))
"$cli" focus "$move_id" >/dev/null
measure_layout workspace-move "$cli" move-node-to-workspace "$second_workspace" --follow
[[ $(status_query workspace-of "$move_id") == "$second_workspace" ]] || { echo "workspace move failed" >&2; pass=0; }
restore_ids=$(status_query ids-in "$selected_monitor" "$second_workspace")
read -r restore_line < <(
  MONITORED_WINDOW_IDS=$restore_ids EXPECT_VISUAL_CHANGE=1 \
    "$work/monitor" layout 2.5 "$cli" move-node-to-workspace "$fixture_workspace" --follow
)
read -r restore_kind restore_ms restore_intermediate <<<"$restore_line"
[[ "$restore_kind" == LAYOUT && "$restore_ms" =~ ^[0-9]+$ && "$restore_intermediate" =~ ^[0-9]+$ ]] || { echo "workspace restore monitor failed: $restore_line" >&2; pass=0; }
assert_measurement workspace-restore "$restore_ms" "$restore_intermediate" "$restore_ids"

close_cg=$(tail -1 "$work/cg-ids")
close_kitty=$(tail -1 "$work/kitty-ids")
monitored=$(status_query ids-in "$selected_monitor" "$fixture_workspace")
read -r close_line < <(CLOSE_WINDOW_ID="$close_cg" MONITORED_WINDOW_IDS="$monitored" EXPECT_VISUAL_CHANGE=1 \
  "$work/monitor" close 2.5 "$kitten_bin" @ close-window --match "id:$close_kitty")
read -r close_kind close_ms close_intermediate <<<"$close_line"
[[ "$close_kind" == CLOSE && "$close_ms" =~ ^[0-9]+$ && "$close_intermediate" =~ ^[0-9]+$ ]] || { echo "close monitor failed: $close_line" >&2; exit 1; }
assert_measurement close "$close_ms" "$close_intermediate" "$monitored"

(( pass )) || exit 1
echo "runtime tiling latency test passed on monitor $selected_monitor (${results[*]}; budget <= ${budget_ms}ms, exposed intermediate frames = 0)"
