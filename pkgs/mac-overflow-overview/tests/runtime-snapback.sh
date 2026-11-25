#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime snapback test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

watch_ms=${WATCH_MS:-3000}
RAPID=${RAPID:-1}

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime snapback test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

status_field() {
  "$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
mon = x['monitors'][0]
ws = mon['workspaces'][0]
print(int(ws['viewport']), x.get('focusedWindow') or 0, len(ws['columns']))
"
}

read -r viewport_before focused_before columns_before <<<"$(status_field)"
if (( columns_before == 0 )); then
  echo "runtime snapback test requires a populated model (found no columns)" >&2
  exit 2
fi

if (( RAPID == 1 )); then
  for _ in 1 2 3 4 5 6; do
    "$cli" pan +1 >/dev/null
    sleep 0.025
    "$cli" pan -1 >/dev/null
    sleep 0.025
  done
  "$cli" pan +1 >/dev/null
else
  "$cli" pan +1 >/dev/null
fi
read -r viewport_after focused_after _ <<<"$(status_field)"

if (( $(python3 -c "print(1 if abs($viewport_after - $viewport_before) < 0.5 else 0)") )); then
  echo "runtime snapback test requires an overflow column (viewport did not move)" >&2
  exit 2
fi

elapsed=0
while (( elapsed < watch_ms )); do
  read -r viewport_now _ _ <<<"$(status_field)"
  if (( $(python3 -c "print(1 if abs($viewport_now - $viewport_after) > 0.5 else 0)") )); then
    echo "snap-back detected: viewport $viewport_after -> $viewport_now after ${elapsed}ms" >&2
    exit 1
  fi
  sleep 0.1
  elapsed=$(( elapsed + 100 ))
done

"$cli" pan -1 >/dev/null
echo "runtime snapback test passed (viewport stable for ${watch_ms}ms)"
