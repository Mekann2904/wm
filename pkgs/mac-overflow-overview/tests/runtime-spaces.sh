#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime spaces test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime spaces test requires an unlocked screen (AX is blind while locked)" >&2
  exit 2
fi

active=$(swift - <<'SWIFT'
import CoreGraphics
guard let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
      let mc = dlsym(cg, "CGSMainConnectionID"),
      let asp = dlsym(cg, "CGSGetActiveSpace")
else { print("unavailable"); exit(0) }
let conn = unsafeBitCast(mc, to: (@convention(c) () -> Int32).self)
let fn = unsafeBitCast(asp, to: (@convention(c) (Int32) -> Int32).self)
print(fn(conn()))
SWIFT
)
if [[ "$active" == "unavailable" ]]; then
  echo "CGS SPI unavailable; the daemon runs the single-context fallback" >&2
  exit 2
fi

reported=$("$cli" status | python3 -c "
import json, sys
x = json.load(sys.stdin)
print(x.get('space', 'missing'))
")
if [[ "$reported" == "missing" ]]; then
  echo "daemon status lacks the space field (running an older binary?)" >&2
  exit 1
fi
if [[ "$reported" != "$active" ]]; then
  echo "daemon space ($reported) disagrees with CGS active space ($active)" >&2
  exit 1
fi

log="$HOME/Library/Application Support/mac-overflow-overview/daemon.log"
if [[ -f "$log" ]]; then
  tail -n 300 "$log" | grep -E "space-sight|space-change|space-prune" | tail -n 5 || true
fi

echo "runtime spaces test passed (active space $active, daemon agrees)"
