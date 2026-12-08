#!/usr/bin/env bash
set -euo pipefail

cli=${WM_CLI:-wm}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "grid-off focus test requires wm on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "grid-off focus test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

status=$("$cli" status 2>/dev/null) || {
  echo "grid-off focus test requires a running daemon" >&2
  exit 2
}

read -r -a display_ids <<<"$(printf '%s' "$status" | python3 -c 'import json, sys; print(" ".join(str(m["id"]) for m in json.load(sys.stdin)["monitors"]))')"
if (( ${#display_ids[@]} < 2 )); then
  echo "grid-off focus test requires two displays" >&2
  exit 2
fi

trace_dir="$HOME/Library/Application Support/mac-overflow-overview"
if [[ ! -f "$trace_dir/trace.enabled" ]]; then
  echo "grid-off focus test requires a trace: $trace_dir/trace.enabled is missing" >&2
  exit 2
fi
trace="$trace_dir/trace.log"

trusted=$(swift -e 'import ApplicationServices; print(AXIsProcessTrusted())' 2>/dev/null || echo false)
if [[ "$trusted" != "true" ]]; then
  echo "grid-off focus test needs a shell trusted for Accessibility" >&2
  exit 2
fi

off=
on=
while [[ $# -gt 0 ]]; do
  case $1 in
    --off) off=${2:-}; shift 2 ;;
    --on) on=${2:-}; shift 2 ;;
    *) echo "usage: $0 [--off DISPLAY_ID --on DISPLAY_ID]" >&2; exit 2 ;;
  esac
done
if [[ -z "$off" && -z "$on" ]]; then
  off=${display_ids[0]}
  on=${display_ids[1]}
elif [[ -z "$off" || -z "$on" ]]; then
  echo "pass both --off and --on, or neither" >&2
  exit 2
fi

connected() {
  local want=$1 id
  shift
  for id in "$@"; do
    [[ "$id" == "$want" ]] && return 0
  done
  return 1
}
connected "$off" "${display_ids[@]}" || { echo "display $off is not connected" >&2; exit 2; }
connected "$on" "${display_ids[@]}" || { echo "display $on is not connected" >&2; exit 2; }
[[ "$off" != "$on" ]] || { echo "--off and --on name the same display" >&2; exit 2; }

read -r off_grid on_grid off_members < <(printf '%s' "$status" | python3 -c '
import json, sys
x = json.load(sys.stdin)
def active(mid):
    m = next((m for m in x["monitors"] if m["id"] == mid), None)
    if m is None:
        sys.exit("display %s is not connected" % mid)
    return next(w for w in m["workspaces"] if w["active"])
off = active(int(sys.argv[1]))
on = active(int(sys.argv[2]))
members = [i for c in off["columns"] for i in c] + off["floating"]
print(off["grid"], on["grid"], len(members))
' "$off" "$on")
if [[ -z "$off_grid" || -z "$on_grid" || -z "$off_members" ]]; then
  echo "cannot read the grid state of displays $off and $on" >&2
  exit 2
fi
if [[ "$on_grid" != "on" ]]; then
  echo "display $on has its grid off; the test needs a tiled display" >&2
  exit 2
fi
if (( off_members == 0 )); then
  echo "display $off has no window on its active workspace" >&2
  exit 2
fi

root=$(cd "$(dirname "$0")/.." && pwd)
turned_off=0
cleanup() {
  if (( turned_off )); then
    "$cli" grid on --monitor "$off" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if [[ "$off_grid" == "on" ]]; then
  "$cli" grid off --monitor "$off" >/dev/null
  turned_off=1
fi
sleep 1

before=0
[[ -f "$trace" ]] && before=$(wc -l <"$trace")
started=$(date +%s)
probe=$(swift "$root/tests/grid-off-focus.swift" --off "$off" --on "$on") || {
  echo "the pointer probe could not run" >&2
  exit 2
}
elapsed=$(( $(date +%s) - started ))

target=$(sed -n 's/^target=\([0-9][0-9]*\) members=.*$/\1/p' <<<"$probe")
members=$(sed -n 's/^target=[0-9][0-9]* members=\(.*\)$/\1/p' <<<"$probe")
if [[ -z "$target" || -z "$members" ]]; then
  echo "the pointer probe printed no target line" >&2
  exit 2
fi
after=0
[[ -f "$trace" ]] && after=$(wc -l <"$trace")
if (( after < before )); then
  echo "the trace rotated during the run; its lines cannot be counted" >&2
  exit 2
fi
appended=
if (( after > 0 )); then
  appended=$(tail -n +"$((before + 1))" "$trace")
fi

raises=0
for member in ${members//,/ }; do
  count=$(grep -c " stacking raise id=$member " <<<"$appended" || true)
  if (( count > raises )); then raises=$count; fi
done
refocuses=$(grep -c "follow-mouse focus id=$target " <<<"$appended" || true)

printf 'grid-off focus: target=%s raises=%s refocuses=%s over %ss\n' "$target" "$raises" "$refocuses" "$elapsed"
if (( raises > 0 )); then
  exit 1
fi
if (( refocuses == 0 )); then
  echo "the target never took focus, so the pointer probe measured nothing" >&2
  exit 2
fi
(( refocuses <= 2 )) && exit 0
exit 1
