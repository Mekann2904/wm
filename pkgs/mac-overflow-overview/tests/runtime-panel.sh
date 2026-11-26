#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime panel test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime panel test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

panel_field() {
  "$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
p = x.get('panel')
if not p:
    print('absent')
else:
    print(int(p['open']), p.get('windowId') or 0, p['width'], p['reservedWidth'])
"
}

if [[ "$(panel_field)" == absent ]]; then
  echo "runtime panel test requires a configured side panel ([panel.app.N] bundle-identifier or owner-name)" >&2
  exit 2
fi

restore() {
  read -r was_open _ <<<"$(panel_field)"
  if (( ! was_open )); then
    "$cli" panel off >/dev/null 2>&1 || true
  fi
}
trap restore EXIT

"$cli" panel on >/dev/null
wait_open() {
  for _ in $(seq 1 80); do
    read -r open _ _ _ <<<"$(panel_field)"
    if (( open )); then
      return 0
    fi
    sleep 0.25
  done
  return 1
}
if ! wait_open; then
  echo "panel did not open (is the configured panel app able to create a window?)" >&2
  exit 1
fi
read -r open_before panel_window width reserved <<<"$(panel_field)"
if (( panel_window == 0 )); then
  echo "open panel reports no docked window id" >&2
  exit 1
fi

member=$(python3 - "$panel_window" <<'EOF'
import json, subprocess, sys
panel_id = int(sys.argv[1])
x = json.loads(subprocess.check_output(["mac-overflow-overview", "status"]))
for mon in x["monitors"]:
    for ws in mon["workspaces"]:
        if panel_id in [w for column in ws["columns"] for w in column] or panel_id in ws["floating"]:
            print("member")
            sys.exit()
print("free")
EOF
)
if [[ "$member" == member ]]; then
  echo "docked window $panel_window appears inside a workspace" >&2
  exit 1
fi

"$cli" workspace next >/dev/null
"$cli" workspace prev >/dev/null
read -r open_after _ _ _ <<<"$(panel_field)"
if (( ! open_after )); then
  echo "workspace switch closed the panel dock" >&2
  exit 1
fi

"$cli" panel off >/dev/null
read -r closed _ _ _ <<<"$(panel_field)"
if (( closed )); then
  echo "panel off did not close the dock" >&2
  exit 1
fi
"$cli" panel on >/dev/null
read -r reopened _ _ _ <<<"$(panel_field)"
if (( ! reopened )); then
  echo "panel on did not reopen the dock" >&2
  exit 1
fi

echo "panel runtime checks passed (window $panel_window, width $width, reserved $reserved)"
