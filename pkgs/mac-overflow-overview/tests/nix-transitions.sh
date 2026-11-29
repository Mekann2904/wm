#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"

if (( $# == 0 )); then
  bare=$(nix-build --no-out-link -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix { plugins = []; }')
  full=$(nix-build --no-out-link -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix {}')
elif (( $# == 2 )); then
  bare=$1
  full=$2
else
  echo "usage: $0 [bare-output full-output]" >&2
  exit 2
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
nm "$bare/bin/mac-overflow-overview" | xcrun swift-demangle > "$scratch/bare.symbols"
nm "$full/bin/mac-overflow-overview" | xcrun swift-demangle > "$scratch/full.symbols"
renderer='Transitions\.(TransitionController|WorkspaceSlideProxy|Animator)'
if grep -qE "$renderer" "$scratch/bare.symbols"; then
  echo 'the plugin-free binary links the transition visuals' >&2
  exit 1
fi
if ! grep -qE "$renderer" "$scratch/full.symbols"; then
  echo 'the default binary does not link the transition visuals' >&2
  exit 1
fi
"$bare/bin/mac-overflow-overview" --self-test > "$scratch/bare.log" 2>&1 && {
  echo 'the shipped binary still carries a --self-test path' >&2
  exit 1
}
if nm "$bare/bin/mac-overflow-overview" | xcrun swift-demangle | grep -q 'OverflowSelfTests'; then
  echo 'the plugin-free binary links the self-test module' >&2
  exit 1
fi
if nm "$full/bin/mac-overflow-overview" | xcrun swift-demangle | grep -q 'OverflowSelfTests'; then
  echo 'the default binary links the self-test module' >&2
  exit 1
fi
echo 'the transition visuals are absent from the plugin-free binary and present in the default binary; neither binary carries the self-test module'
