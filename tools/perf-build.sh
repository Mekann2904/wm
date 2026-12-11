#!/bin/bash
# perf-build.sh: build the core without plugins the way a bare nix build does,
# from the working tree, and keep the binaries under a label for A/B runs.
#
#   tools/perf-build.sh LABEL            -> $PERF_BIN_DIR/wm-LABEL (default /tmp/wm-core-perf/bin)
#
# plugins/ is parked outside the package and the three generated selection
# files are re-emitted for an empty WM_PLUGINS for the duration of the build;
# both come back when the script exits. A SIGKILL mid-build leaves them parked
# in the directory the script prints.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
label=${1:?usage: perf-build.sh LABEL}
out=${PERF_BIN_DIR:-/tmp/wm-core-perf/bin}
generated=(Sources/CLI/InstalledPlugins.swift tests/InstalledPluginSuites.swift Sources/WmSelfTests/OptionalSuites.swift)
park=$(mktemp -d /tmp/wm-perf-build.XXXXXX)

restore() {
  git -C "$root" checkout -q -- "${generated[@]}"
  if [[ -d "$park/plugins" ]]; then
    mv "$park/plugins" "$root/plugins"
  fi
  rmdir "$park" 2>/dev/null || true
}
trap restore EXIT

cd "$root"
echo "plugins parked in $park"
mv plugins "$park/plugins"
export WM_PLUGINS=""
python3 tools/plugin-list.py --check
python3 tools/plugin-list.py --check
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
python3 tools/plugin-list.py --emit-suites > tests/InstalledPluginSuites.swift
python3 tools/plugin-list.py --emit-optional-suites > Sources/WmSelfTests/OptionalSuites.swift
swift build -c release
mkdir -p "$out"
cp .build/release/wm "$out/wm-$label"
cp .build/release/wm-diagnostics "$out/wm-diagnostics-$label"
restore
git -C "$root" status --short -- plugins "${generated[@]}"
ls -la "$out/wm-$label" "$out/wm-diagnostics-$label"
