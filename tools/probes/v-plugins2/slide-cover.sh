#!/bin/bash
# The slide's cover on screen, mid-slide: a red panel stands in for a window of the workspace being left, the
# slide moves its snapshot 1500 pt right under a cover whose wallpaper is green, and a capture of the display
# taken while the cover stands tells what shows under the window's old frame. Needs the screen recording grant.
#   tools/probes/v-plugins2/slide-cover.sh main   OUT-DIR   the tree as it is
#   tools/probes/v-plugins2/slide-cover.sh fixed  OUT-DIR   the desktop image first, the display capture only when there is none
# Copies the package to .build/slide-cover-src, registers the probe there and runs the binary of that build.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
here="$(dirname "$0")"
mode=${1:-main}
out=${2:-/tmp/wm-slide-cover/$mode}
scratch=.build/slide-cover-src
mkdir -p "$scratch" "$out"
cp -R Package.swift Sources plugins tests "$scratch"/
python3 "$here/patch.py" "$scratch" "$mode"
cp "$here/SlideCoverProbe.swift" "$scratch/plugins/Transitions/Tests/"
cd "$scratch"
swift build --product wm-diagnostics >&2
.build/debug/wm-diagnostics --probe-slide-cover --out "$out"
