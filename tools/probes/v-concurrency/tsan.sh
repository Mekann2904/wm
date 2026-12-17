#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
here="$(dirname "$0")"
scratch=.build/tsan-src
rm -rf "$scratch"
mkdir -p "$scratch"
cp -R Package.swift Sources plugins tests "$scratch"/
python3 "$here/patch.py" "$scratch"
cp "$here/ProbeTsan.swift" "$scratch/Sources/WmSelfTests/"
cp "$here/ProbeSlideIsActive.swift" "$scratch/plugins/Transitions/Tests/"
cd "$scratch"
swift build -Xswiftc -sanitize=thread --product wm-diagnostics
TSAN_OPTIONS=halt_on_error=0 .build/debug/wm-diagnostics --self-test > tsan.log 2>&1 || true
grep -n "^probe\|^SUMMARY\|^  Read of\|^  Previous\|^  Write of\|^    #0 " tsan.log | grep -v "^.*#0 .*(lib" | head -60
