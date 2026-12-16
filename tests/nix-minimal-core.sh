#!/usr/bin/env bash
# The minimal-core matrix: the plugin-free, the default and an external-plugin build.
#
# Every feature that moved out of the core is probed the same way in all three
# outputs: its symbols are absent from the plugin-free binary and present in the
# default one, the commands it took with it are refused by the plugin-free binary
# when it is given one (exit 2 and `unknown command: <command>`), absent from its
# usage and listed once by the default one, and no shipped binary carries the
# self-test module. `nix-build` is needed unless the three outputs are given.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

program=wm
if (( $# == 0 )); then
  bare=$(nix-build --no-out-link -E 'with import <nixpkgs> {}; callPackage ./default.nix { plugins = []; }')
  full=$(nix-build --no-out-link -E 'with import <nixpkgs> {}; callPackage ./default.nix {}')
  external=$(nix-build --no-out-link -E 'with import <nixpkgs> {}; callPackage ./default.nix { plugins = [ "Fixture" ]; pluginSources = { Fixture = ./tests/fixture-plugin; }; }')
elif (( $# == 3 )); then
  bare=$1
  full=$2
  external=$3
else
  echo "usage: $0 [bare-output full-output external-output]" >&2
  exit 2
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
for name in bare full external; do
  binary="${!name}/bin/$program"
  [ -x "$binary" ] || { echo "$name output has no bin/$program" >&2; exit 1; }
  nm "$binary" | xcrun swift-demangle > "$scratch/$name.symbols"
  strings "$binary" > "$scratch/$name.strings"
  "$binary" usage > "$scratch/$name.usage" 2>&1 || true
done

# feature<TAB>demangled symbol regex<TAB>command it kept under its moved core name, or -
features=$'active-border\tActiveBorder\\.(ActiveBorderController|ActiveBorderView)\t-\n'
features+=$'bar\tWmBarHost\\.(BarController|BarMain)\t-\n'
features+=$'drop-indicator\tDropIndicator\\.Feature\t-\n'
features+=$'transitions\tTransitions\\.(TransitionController|WorkspaceSlideProxy|Animator)\t-\n'
features+=$'input-profile\tInputProfile\t-\n'
features+=$'measure-corners\tCornerMeasurement\tmeasure-corners\n'
features+=$'maximize\tMaximize\\.(MaximizePins|Feature)\tfullscreen\n'
features+=$'overview\tOverview\\.(OverviewCoordinator|OverlayPanel)\toverview\n'
features+=$'panel\tPanel\\.(PanelController|Feature)\tpanel\n'
features+=$'zen\tZen\\.(ZenPins|ZenRules|Feature)\tzen'
missing=0
while IFS=$'\t' read -r name symbols command; do
  if grep -qE "$symbols" "$scratch/bare.symbols"; then
    echo "the plugin-free binary links $name ($symbols)" >&2
    missing=1
  fi
  if ! grep -qE "$symbols" "$scratch/full.symbols"; then
    echo "the default binary does not link $name ($symbols)" >&2
    missing=1
  fi
  if [[ "$command" != - ]]; then
    for name2 in bare external; do
      if grep -qE "^\s*$command(\s|$)" "$scratch/$name2.usage"; then
        echo "the $name2 binary lists the command $command" >&2
        missing=1
      fi
    done
    status=0
    mkdir -p "$scratch/home"
    CFFIXED_USER_HOME="$scratch/home" "$bare/bin/$program" "$command" > "$scratch/bare-$command.answer" 2>&1 || status=$?
    if (( status != 2 )) || ! grep -qF "unknown command: $command" "$scratch/bare-$command.answer"; then
      echo "the plugin-free binary given $command exits $status; expected 2 with 'unknown command: $command'" >&2
      missing=1
    fi
    count=$(grep -cE "^\s*$command(\s|$)" "$scratch/full.usage" || true)
    if (( count != 1 )); then
      echo "the default binary lists $command $count times, expected once" >&2
      missing=1
    fi
  fi
done <<< "$features"
for name in bare full external; do
  if grep -q 'WmSelfTests' "$scratch/$name.symbols"; then
    echo "the $name binary links the self-test module" >&2
    missing=1
  fi
  if "${!name}/bin/$program" --self-test > "$scratch/$name.selftest" 2>&1; then
    echo "the $name binary still carries a --self-test path" >&2
    missing=1
  fi
done
if grep -qE '^\s*fixture:ping(\s|$)' "$scratch/bare.usage" || ! grep -qE '^\s*fixture:ping(\s|$)' "$scratch/external.usage"; then
  echo 'the external plugin is absent from the external build or present in the plugin-free one' >&2
  missing=1
fi
if grep -q 'daemon | bar' "$scratch/bare.usage" || ! grep -q 'daemon | bar' "$scratch/full.usage"; then
  echo 'the bar program is listed by the plugin-free binary or missing from the default one' >&2
  missing=1
fi
if (( missing )); then
  echo 'minimal core matrix: FAIL' >&2
  exit 1
fi
sizes=""
for name in bare full external; do
  size=$(( $(wc -c < "${!name}/bin/$program") ))
  sizes+=" $name=$size"
done
feature_count=$(grep -c . <<< "$features")
moved=()
while IFS=$'\t' read -r _name _symbols command; do
  [[ "$command" != - ]] && moved+=("$command")
done <<< "$features"
listed=
for command in "${moved[@]}"; do
  listed+="${listed:+, }$command"
done
if (( ${#moved[@]} > 1 )); then
  last=${moved[-1]}
  listed="${listed%, "$last"} and $last"
fi
echo "minimal core matrix: PASS ($feature_count features out of the plugin-free binary and into the default one; $listed refused by the plugin-free binary with exit 2 and listed once by the default one; the external plugin listed only by its build; the bar program listed only with a plugin; no shipped binary carries the self-test module;$sizes B)"
exit 0
