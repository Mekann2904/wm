#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  --random)
    export WM_PROPERTY_CASES="${WM_PROPERTY_CASES-1000}"
    export WM_PROPERTY_SEED="${WM_PROPERTY_SEED-$(od -An -N8 -tu8 /dev/urandom | tr -d ' ')}"
    echo "WM_PROPERTY_SEED=$WM_PROPERTY_SEED WM_PROPERTY_CASES=$WM_PROPERTY_CASES"
    exec swift run wm-diagnostics --self-test
    ;;
  ''|--deep) ;;
  *) echo 'usage: bash tests/verify-safety.sh [--deep | --random]' >&2; exit 2 ;;
esac

swift --version
nix --version
swift test
system=$(nix --extra-experimental-features nix-command eval --impure --raw --expr builtins.currentSystem)
nix --extra-experimental-features 'nix-command flakes' build --no-link -L "path:.#checks.$system.spec"
if [[ ${1:-} == --deep ]]; then
  swift test --scratch-path .build/safety-strict -Xswiftc -strict-concurrency=complete
  swift test --scratch-path .build/safety-thread --sanitize=thread
  ASAN_OPTIONS="${ASAN_OPTIONS:-quarantine_size_mb=1}" \
    swift test --scratch-path .build/safety-address --sanitize=address
fi
