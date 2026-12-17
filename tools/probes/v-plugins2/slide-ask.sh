#!/bin/bash
# The slide's content asks on its own path, one cold process a sample, and the medians. The display
# capture asks for the shareable content and takes a screenshot; the snapshots ask again unless the
# content is held from the first ask. Needs the screen recording grant.
#   tools/probes/v-plugins2/slide-ask.sh [samples]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
runs=${1:-9}
swift build --product wm-diagnostics >&2
bin="$(swift build --show-bin-path)/wm-diagnostics"
out=$(mktemp -d)
for _ in $(seq "$runs"); do
  "$bin" --bench-slide-ask | tee -a "$out/samples"
done
for field in display-capture snapshots total; do
  median=$(grep -o "$field=[0-9.]*ms" "$out/samples" | cut -d= -f2 | tr -d m | sort -n | awk '{ a[NR] = $1 } END { printf "%.1f", a[int((NR + 1) / 2)] }')
  echo "slide-ask median over $runs samples: $field=${median}ms"
done
rm -rf "$out"
