#!/usr/bin/env bash
set -euo pipefail

cli=${MAC_OVERFLOW_CLI:-mac-overflow-overview}
if ! command -v "$cli" >/dev/null 2>&1; then
  echo "runtime wallpaper test requires mac-overflow-overview on PATH" >&2
  exit 2
fi

locked=$(swift -e 'import CoreGraphics; print((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Int ?? 0)' 2>/dev/null || echo 1)
if (( locked )); then
  echo "runtime wallpaper test requires an unlocked screen" >&2
  exit 2
fi

if ! "$cli" wallpaper:on 2>/dev/null; then
  echo "runtime wallpaper test requires a configured plugin.wallpaper directory (the directory key under [plugin.wallpaper])" >&2
  exit 2
fi

restore() {
  "$cli" wallpaper:off >/dev/null 2>&1 || true
}
trap restore EXIT

picker_geometry() {
  swift -e '
import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
for window in list ?? [] where (window[kCGWindowOwnerName as String] as? String) == "mac-overflow-overview" {
    guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
          bounds["Width"] ?? 0 > 200, bounds["Width"] ?? 0 < 300,
          (window[kCGWindowLayer as String] as? Int) == 3
    else { continue }
    print(Int(bounds["X"] ?? -1), Int(bounds["Y"] ?? -1), Int(bounds["Width"] ?? -1), Int(bounds["Height"] ?? -1))
    exit(0)
}
print("absent")
' 2>/dev/null
}

geometry="$(picker_geometry)"
if [[ "$geometry" == absent ]]; then
  echo "FAIL: picker window not found at floating layer with ~260pt width" >&2
  exit 1
fi
read -r x y width height <<<"$geometry"
if (( x > 30 )); then
  echo "FAIL: picker x=$x is not at the left work-area edge" >&2
  exit 1
fi
echo "picker window: x=$x y=$y ${width}x${height}"

"$cli" wallpaper:off >/dev/null
if [[ "$(picker_geometry)" != absent ]]; then
  echo "FAIL: picker still on screen after wallpaper:off" >&2
  exit 1
fi
echo "wallpaper runtime checks passed"
