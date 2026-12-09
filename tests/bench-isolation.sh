#!/usr/bin/env bash
# The daemon's trace marker and state.json live in Library/Application Support/
# mac-overflow-overview under the home, and CFFIXED_USER_HOME moves that home.
# A bench that resolved those live paths would write there, so this check fakes it.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if (( $# > 1 )); then
  echo "usage: $0 [wm-diagnostics binary]" >&2
  exit 2
fi

binary=
if (( $# == 1 )); then
  binary=$1
  [[ "$binary" == /* ]] || binary=$PWD/$binary
fi

cd "$root"

if [[ -z "$binary" ]]; then
  scratch=${WM_SCRATCH_PATH:-.build}
  swift build -c release --product wm-diagnostics --scratch-path "$scratch" >&2
  binary=$(swift build -c release --product wm-diagnostics --scratch-path "$scratch" --show-bin-path)/wm-diagnostics
fi
if [[ ! -x "$binary" ]]; then
  echo "no wm-diagnostics binary at $binary" >&2
  exit 1
fi

listing() {
  [[ -d "$1" ]] || return 0
  find "$1" -mindepth 1 | sort | while IFS= read -r path; do
    if [[ -f "$path" ]]; then
      printf '%s\t%s\n' "$(shasum -a 256 "$path" | awk '{print $1}')" "${path#"$1"/}"
    else
      printf 'dir\t%s\n' "${path#"$1"/}"
    fi
  done
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
home=$work/home
support="$home/Library/Application Support/mac-overflow-overview"
mkdir -p "$support"
: > "$support/trace.enabled"

real=$(cd "$home" && pwd -P)
reported=$(CFFIXED_USER_HOME="$home" xcrun swift -e 'import Foundation; print(NSHomeDirectory())' 2>"$work/control" || true)
control_error=$(<"$work/control")
if [[ ! -d "$reported" ]]; then
  echo "CFFIXED_USER_HOME=$home did not reach Foundation: NSHomeDirectory() gave '$reported'" >&2
  if [[ -n "$control_error" ]]; then
    printf '%s\n' "$control_error" >&2
  fi
  exit 2
fi
control=$(cd "$reported" && pwd -P)
if [[ "$control" != "$real" ]]; then
  echo "CFFIXED_USER_HOME=$home did not move the home: NSHomeDirectory() gave $control, not $real" >&2
  if [[ -n "$control_error" ]]; then
    printf '%s\n' "$control_error" >&2
  fi
  exit 2
fi

before=$(listing "$support")

exit_code=0
bench_output=$(CFFIXED_USER_HOME="$home" BENCH_ROUNDS=1 "$binary" --bench 2>&1) || exit_code=$?
printf '%s\n' "$bench_output"
if (( exit_code != 0 )); then
  echo "the --bench run exited $exit_code" >&2
  exit 1
fi
if ! grep -q '^bench samples=' <<<"$bench_output" || ! grep -qx 'errors=0' <<<"$bench_output"; then
  echo "the binary did not run the bench" >&2
  exit 1
fi

exit_code=0
tick_output=$(CFFIXED_USER_HOME="$home" "$binary" --bench-tick --iterations 200 2>&1) || exit_code=$?
printf '%s\n' "$tick_output"
if (( exit_code != 0 )); then
  echo "the --bench-tick run exited $exit_code" >&2
  exit 1
fi
if ! grep -q '^tick windows=' <<<"$tick_output"; then
  echo "the binary did not run the bench" >&2
  exit 1
fi

exit_code=0
overview_output=$(CFFIXED_USER_HOME="$home" "$binary" --bench-overview 1 2>&1) || exit_code=$?
printf '%s\n' "$overview_output"
if (( exit_code != 0 )); then
  echo "the --bench-overview run exited $exit_code" >&2
  exit 1
fi
if ! grep -q '^overview phase=open footprint_bytes=.* opened=1$' <<<"$overview_output"; then
  echo "the overview bench never held an open panel" >&2
  exit 1
fi
if ! grep -q '^overview phase=closed footprint_bytes=' <<<"$overview_output"; then
  echo "the binary did not run the overview bench" >&2
  exit 1
fi
# The overview's prewarm draws its panels at alpha 0, which decodes the desktop pictures; a
# first open without that would pay each decode (240-326 ms against 11 ms, 2026-12-10).
if ! grep -q '^overview phase=prewarmed .*wallpaper_decodes=[1-9]' <<<"$overview_output"; then
  echo "the overview prewarm decoded no desktop picture" >&2
  exit 1
fi

after=$(listing "$support")

if [[ "$before" != "$after" ]]; then
  echo "the daemon's directory under $home now holds:" >&2
  printf '%s\n' "${after:-<empty>}" >&2
  echo "the bench wrote into the daemon's directory" >&2
  exit 1
fi

echo "bench left the fake home's daemon directory content unchanged: 1"
