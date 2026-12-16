#!/bin/bash
# The gates of a working tree: every check of wm-build.nix's checkPhase that needs no built binary,
# run on the tree as it is. One command before a commit, and the first step of tests/verdict.sh.
# Some compile SIL or typecheck with the swiftc on PATH. Each line is a gate's last output line.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
rc=0
n=0
run() {
  local name="$1"; shift
  local out
  out=$("$@" 2>&1); local code=$?
  n=$((n + 1))
  printf '%-28s %s\n' "$name" "$(printf '%s' "$out" | tail -1 | cut -c1-150)"
  [ $code = 0 ] || rc=1
}
run 'readme-tables --check'  python3 tools/readme-tables.py --check
run 'readme-examples --check' python3 tools/readme-examples.py --check
run readme-examples-selftest python3 tools/readme-examples.py --self-test
run 'breaking-changes --check' python3 tools/breaking-changes.py --check
run breaking-changes-selftest python3 tools/breaking-changes.py --self-test
run contract-snapshot       python3 tools/contract-snapshot.py --self-test
run nix-input-check         python3 tools/nix-input-check.py --self-test
run nix-profile-check       python3 tools/nix-profile-check.py --self-test
run apple-api               python3 tools/apple-api.py --check
run layout                  python3 tools/layout.py --self-test
run plugin-list             python3 tools/plugin-list.py --check
run plugin-manifest         python3 tools/plugin_manifest.py --self-test
run target-gate             python3 tools/target-gate.py --self-test
run target-table            python3 tools/target-gate.py --check
run plugin-api              python3 tools/plugin-api.py --check
run boot-list               python3 tools/boot-list.py --check
run window-managers         python3 tools/window-managers.py --check
run window-managers-selftest python3 tools/window-managers.py --self-test
run wait-list               python3 tools/wait-list.py --check
run wait-list-self-test     python3 tools/wait-list.py --self-test
run layer-gate              python3 tools/layer-gate.py
run machine-gate            python3 tools/machine-gate.py --check
run machine-gate-selftest    python3 tools/machine-gate.py --self-test
[ $rc = 0 ] && echo "gates: PASS ($n)" || echo "gates: FAIL ($n run)"
exit $rc
