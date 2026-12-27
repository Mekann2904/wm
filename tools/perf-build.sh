#!/bin/bash
# Build a plugin-free copy of the working sources without touching the checkout.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
label=${1:?usage: perf-build.sh LABEL}
out=${PERF_BIN_DIR:-/tmp/wm-core-perf/bin}
stage=$(mktemp -d "${TMPDIR:-/tmp}/wm-perf-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT

cd "$root"
export WM_PLUGINS="" WM_BAR=0
python3 tools/plugin-list.py --check
cp -R Package.swift Sources tests "$stage/"
python3 tools/plugin-list.py --root "$stage" --write
swift build --package-path "$stage" -c release
mkdir -p "$out"
for binary in wm wm-diagnostics; do
  cp "$stage/.build/release/$binary" "$out/$binary-$label"
done
ls -la "$out/wm-$label" "$out/wm-diagnostics-$label"
