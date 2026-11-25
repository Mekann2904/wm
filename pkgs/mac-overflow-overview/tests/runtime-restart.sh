#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime restart test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime restart test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

if ! "$cli" status >/dev/null 2>&1; then
  echo "runtime restart test requires a running daemon" >&2
  exit 2
fi

modeled=$("$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
print(sum(len(w['columns']) + len(w['floating']) for m in x['monitors'] for w in m['workspaces']))
")
if (( modeled < 2 )); then
  echo "runtime restart test requires at least 2 modeled windows (have $modeled)" >&2
  exit 2
fi

summary='
import json, sys
x = json.load(sys.stdin)
def workspace(w):
    return {"id": w["id"], "columns": w["columns"], "floating": sorted(w["floating"])}
print(json.dumps([
    {"monitor": m["id"], "active": next(w["id"] for w in m["workspaces"] if w["active"]),
     "workspaces": [workspace(w) for w in m["workspaces"]]}
    for m in x["monitors"]
], sort_keys=True))
'

before=$("$cli" status | python3 -c "$summary")

"$cli" prepare-restart >/dev/null

for _ in $(seq 1 40); do
  if ! "$cli" status >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done
if "$cli" status >/dev/null 2>&1; then
  echo "daemon did not exit after prepare-restart" >&2
  exit 1
fi

nohup "$cli" daemon >/dev/null 2>&1 &
ready=1
for _ in $(seq 1 40); do
  if "$cli" status >/dev/null 2>&1; then
    ready=0
    break
  fi
  sleep 0.25
done
if (( ready )); then
  echo "daemon did not come back after restart" >&2
  exit 1
fi

sleep 1
after=$("$cli" status | python3 -c "$summary")

if [[ "$before" == "$after" ]]; then
  echo "runtime restart test passed ($modeled modeled windows survived the restart)"
  exit 0
fi

echo "window management state changed across the daemon restart:" >&2
echo "before: $before" >&2
echo "after:  $after" >&2
exit 1
