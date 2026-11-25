#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime fullscreen test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime fullscreen test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

field() {
  "$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
focused = x.get('focusedWindow') or 0
for mon in x['monitors']:
    for ws in mon['workspaces']:
        for column in ws['columns']:
            if focused in column:
                print(focused, ws.get('maximized') or 0, ws['id'], ws['columns'])
                sys.exit()
print(focused, 0, 0, [])
"
}

restore() {
  state=$(field)
  read -r _ maximized _ _ <<<"$state"
  if (( maximized )); then
    "$cli" fullscreen off >/dev/null 2>&1 || true
  fi
}
trap restore EXIT

read -r focused_before maximized_before ws_id columns_before <<<"$(field)"
if (( focused_before == 0 )); then
  echo "runtime fullscreen test requires a tiled focused window" >&2
  exit 2
fi
if (( maximized_before )); then
  "$cli" fullscreen off >/dev/null
fi

wait_for() {
  local expected=$1
  for _ in $(seq 1 40); do
    state=$(field)
    read -r focused_now maximized_now _ columns_now <<<"$state"
    if (( maximized_now == expected )) \
      && (( focused_now == focused_before )) \
      && [[ "$columns_now" == "$columns_before" ]]; then
      return 0
    fi
    sleep 0.025
  done
  echo "maximize state did not settle to $expected" >&2
  return 1
}

"$cli" fullscreen on >/dev/null
wait_for "$focused_before"

"$cli" focus right >/dev/null
state=$(field)
read -r focused_locked _ _ columns_locked <<<"$state"
if (( focused_locked != focused_before )); then
  echo "focus escaped the maximized window: $focused_before -> $focused_locked" >&2
  exit 1
fi

"$cli" fullscreen toggle >/dev/null
wait_for 0

echo "runtime fullscreen test passed (maximize toggled and restored)"
