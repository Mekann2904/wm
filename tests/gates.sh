#!/bin/bash
# The gates of a working tree: every check of wm-build.nix's checkPhase that needs no built binary,
# run on the tree as it is. One command before a commit, and the first step of tests/verdict.sh.
# Some compile SIL or typecheck with the swiftc on PATH. Each line is a gate's last output line.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/wm-gates.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
rc=0
n=0
names=()
pids=()
launch() {
  local name="$1"; shift
  local index=$n
  names[$index]="$name"
  "$@" >"$tmp/$index.out" 2>&1 &
  pids[$index]=$!
  n=$((n + 1))
}
launch 'readme-tables --check'  python3 tools/readme-tables.py --check
launch 'readme-examples --check' python3 tools/readme-examples.py --check
launch readme-examples-selftest python3 tools/readme-examples.py --self-test
launch 'breaking-changes --check' python3 tools/breaking-changes.py --check
launch breaking-changes-selftest python3 tools/breaking-changes.py --self-test
launch contract-snapshot       python3 tools/contract-snapshot.py --self-test
launch nix-input-check         python3 tools/nix-input-check.py --self-test
launch nix-profile-check       python3 tools/nix-profile-check.py --self-test
launch apple-api               python3 tools/apple-api.py --check
launch layout                  python3 tools/layout.py --self-test
launch plugin-list             python3 tools/plugin-list.py --check
launch plugin-manifest         python3 tools/plugin_manifest.py --self-test
launch target-gate             python3 tools/target-gate.py --self-test
launch target-table            python3 tools/target-gate.py --check
launch plugin-api              python3 tools/plugin-api.py --check
launch boot-list               python3 tools/boot-list.py --check
launch window-managers         python3 tools/window-managers.py --check
launch window-managers-selftest python3 tools/window-managers.py --self-test
launch wait-list               python3 tools/wait-list.py --check
launch wait-list-self-test     python3 tools/wait-list.py --self-test
launch layer-gate              python3 tools/layer-gate.py
launch machine-gate            python3 tools/machine-gate.py --check
launch machine-gate-selftest    python3 tools/machine-gate.py --self-test
for ((i = 0; i < n; i++)); do
  wait "${pids[$i]}"
  code=$?
  out=$(cat "$tmp/$i.out")
  printf '%-28s %s\n' "${names[$i]}" "$(printf '%s' "$out" | tail -1 | cut -c1-150)"
  [ $code = 0 ] || rc=1
done
[ $rc = 0 ] && echo "gates: PASS ($n)" || echo "gates: FAIL ($n run)"
exit $rc
