#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime recovery test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime recovery test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

onscreen=$(swift - <<'SWIFT'
import CoreGraphics
let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
print(infos.filter { info in
    guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { return false }
    let b = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let w = (b["Width"] as? Double) ?? 0, h = (b["Height"] as? Double) ?? 0
    return w > 200 && h > 200
}.count)
SWIFT
)
if (( onscreen == 0 )); then
  echo "runtime recovery test requires at least one large on-screen window" >&2
  exit 2
fi

for _ in $(seq 1 12); do
  modeled=$("$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
print(sum(len(w['columns']) + len(w['floating']) for mon in x['monitors'] for w in mon['workspaces']))
")
  if (( modeled > 0 )); then
    echo "runtime recovery test passed ($onscreen on-screen windows, $modeled modeled entries)"
    exit 0
  fi
  sleep 0.5
done

echo "model is empty while $onscreen windows are on screen — adoption failed after blindness" >&2
exit 1
