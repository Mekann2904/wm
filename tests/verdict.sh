#!/bin/bash
# The verdict of one revision: what anyone re-runs, from a checkout and its lock on Darwin, to judge
# the revision as this repository judges it. The checkout is clean and at the revision.
#
#   bash tests/verdict.sh
#
# Every step runs on an isolated checkout of HEAD (a detached worktree), so nothing a step writes
# (the input check's junk and marker, the xref's index) lands in the working tree, and a Nix build
# queued elsewhere cannot copy a half-written tree. nixpkgs is the lock's, never a channel's.
#
# A step has a class: structure reads the tree and its references, schema is an evaluation, compile
# is a Swift build, runtime runs a binary or a stub world, model checks a TLA+ spec. The last line
# is the verdict: PASS when every step passed, FAIL when one failed, INCOMPLETE when one was skipped
# for want of a tool this machine lacks (a skip is never a pass). Exit status 0, 1, 2.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
dirty=$(git status --porcelain)
if [ -n "$dirty" ]; then
  echo "verdict: REFUSED, the verdict is of a revision; commit or stash first:" >&2
  printf '%s\n' "$dirty" | head -5 >&2
  exit 2
fi
rev=$(git rev-parse --short HEAD)
git worktree prune
tmp=$(mktemp -d "${TMPDIR:-/tmp}/wm-verdict-XXXXXX") || exit 2
wt=$tmp/checkout
git worktree add --detach "$wt" HEAD >/dev/null 2>&1 || { echo "verdict: REFUSED, no detached worktree of HEAD" >&2; exit 2; }
trap 'git worktree remove --force "$wt" >/dev/null 2>&1; rmdir "$tmp" >/dev/null 2>&1' EXIT

nixpkgs=$(cd "$wt" && nix eval --raw --impure --expr "(builtins.getFlake \"git+file://$wt\").inputs.nixpkgs.outPath" 2>/dev/null) \
  || { echo "verdict: REFUSED, the lock's nixpkgs does not evaluate" >&2; exit 2; }
system=$(cd "$wt" && nix eval --raw --impure --expr builtins.currentSystem)
locked=$(cd "$wt" && nix flake metadata --json --no-write-lock-file 2>/dev/null \
  | python3 -c 'import json, sys; locked = json.load(sys.stdin)["locks"]["nodes"]["nixpkgs"]["locked"]; print(locked.get("rev") or locked["narHash"])')
echo "verdict of $rev on $system: nixpkgs ${locked:0:12}, the lock's"

passed=0
failed=0
skipped=0
structure=0
schema=0
compile=0
runtime=0
model=0
count() {  # COUNT CLASS...: one more passed step in each class
  local c
  for c in "$@"; do eval "$c=\$((\$c + 1))"; done
  passed=$((passed + 1))
}
step() {  # step CLASS... NAME COMMAND...: run in the isolated checkout; the last line says the result
  local classes=$1 name=$2
  shift 2
  local out code last
  out=$(cd "$wt" && "$@" 2>&1); code=$?
  last=$(printf '%s' "$out" | tail -1 | cut -c1-150)
  if [ $code = 0 ]; then
    echo "[$classes] PASS $name: $last"
    count $classes
  else
    echo "[$classes] FAIL $name (exit $code): $(printf '%s' "$out" | tail -3 | cut -c1-400 | tr '\n' ' ')"
    failed=$((failed + 1))
  fi
}
skip() {  # skip CLASS NAME WHY
  echo "[$1] SKIP $2: $3"
  skipped=$((skipped + 1))
}
class_of() {  # the classes of a check flake.nix declares; a check with no class fails the verdict
  case "$1" in
    gates) echo "structure compile" ;;
    matrix|deployment|cells) echo "compile runtime" ;;
    homeManager) echo "schema runtime" ;;
    activation|contract) echo "runtime" ;;
    asset) echo "schema" ;;
    spec) echo "model" ;;
    *) echo "" ;;
  esac
}

step structure gates bash tests/gates.sh
step schema nix-input-check env NIX_PATH="nixpkgs=$nixpkgs" python3 tools/nix-input-check.py
step schema nix-profile-check env NIX_PATH="nixpkgs=$nixpkgs" python3 tools/nix-profile-check.py
step schema config-render-check env NIX_PATH="nixpkgs=$nixpkgs" python3 tools/config-render-check.py

# The cross-reference and the layer matrix, once per revision: cached by what the xref reads (the
# Swift files under Sources, plugins and tests, and Package.swift), by its two tools and by the
# directory it keeps closed, so a revision that changes none of them reuses it and one that changes
# any gets a fresh one.
#
# The kit (Sources/WmSelfTests) stays closed. The layer matrix gates the references of the layered
# files, and none of them writes into the kit, so what the closure gives up is what no gate reads:
# the references written into the kit (on 3465d9d: 34 file pairs from the plugins' suites, 13 from
# tests/, 229 inside the kit). What it saves is the crashes: 26 of the kit's 76 files crash
# SourceKit on a reference query, and the waits around their 43 crashes and restarts were 418 s of
# a 568 s run (measured 2026-12-17 on a 10-core machine: 527-569 s with the kit open, 85-95 s
# closed, the same layer matrix). Sources/WmRuntime/InputController.swift crashes too, and
# tools/xref.py's tolerance stays for it.
cache=${XDG_CACHE_HOME:-$HOME/.cache}/wm/verdict
closed=Sources/WmSelfTests
key=$({ git ls-tree -r HEAD -- Sources plugins tests | grep -E '\.swift$'; git rev-parse HEAD:Package.swift HEAD:tools/xref.py HEAD:tools/layer-matrix.py; echo "$closed"; } | shasum -a 256 | cut -c1-16)
xref=$cache/xref/$key
if ! command -v sourcekit-lsp >/dev/null 2>&1; then
  skip structure xref "sourcekit-lsp is not on PATH; the revision's cross-reference is not read"
  skip structure layer-matrix "no cross-reference (xref was skipped)"
else
  if [ -s "$xref/xref-summary.txt" ]; then
    echo "[structure] PASS xref: the cross-reference of these trees is cached ($key)"
    count structure
  else
    rm -rf "$xref"
    step structure xref python3 tools/xref.py --package "$wt" --out "$xref" --skip "$closed"
  fi
  if [ -s "$xref/xref-summary.txt" ]; then
    step structure layer-matrix python3 tools/layer-matrix.py --root "$wt" --xref "$xref"
  else
    skip structure layer-matrix "xref gave no cross-reference"
  fi
fi

# The flake's checks in one build, without NIX_PATH: no <nixpkgs> of a channel can be reached. Nix
# builds what the checks share where it is first needed, and --keep-going lets a check that does
# not depend on a failed one finish (measured 2026-12-17: in one nix build, four cells ran their
# buildPhase at once, 5 min 35 s each; one build a step ran them one after another). After a failed
# build each check is read in the store, so the verdict still says which built and which did not.
names=$(cd "$wt" && env -u NIX_PATH nix eval --json ".#checks.$system" --apply builtins.attrNames 2>/dev/null | tr -d '[]"' | tr ',' ' ')
[ -n "$names" ] || { echo "verdict: REFUSED, the flake declares no checks for $system" >&2; exit 2; }
installables=( )
for name in $names; do
  [ -z "$(class_of "$name")" ] || installables+=( ".#checks.$system.$name" )
done
code=0
if [ ${#installables[@]} -gt 0 ]; then
  out=$(cd "$wt" && env -u NIX_PATH nix build "${installables[@]}" --no-link --no-write-lock-file --keep-going 2>&1); code=$?
fi
states='{}'
if [ $code != 0 ]; then
  printf '%s\n' "$out" > "$tmp/nix-build.log"
  states=$(cd "$wt" && env -u NIX_PATH nix eval --json ".#checks.$system" \
    --apply 'checks: builtins.mapAttrs (_: check: { out = check.outPath; drv = check.drvPath; }) checks' 2>/dev/null || echo '{}')
fi
store_path() {  # NAME FIELD: where a check's output or derivation is, from the flake's evaluation
  printf '%s' "$states" | python3 -c 'import json, sys; print(json.load(sys.stdin).get(sys.argv[1], {}).get(sys.argv[2], ""))' "$1" "$2"
}
for name in $names; do
  classes=$(class_of "$name")
  if [ -z "$classes" ]; then
    echo "[-] FAIL flake $name: tests/verdict.sh names no class for this check; a check is not judged until it has one"
    failed=$((failed + 1))
  elif [ $code = 0 ]; then
    echo "[$classes] PASS flake $name: built with every check of the flake in one nix build"
    count $classes
  elif [ -e "$(store_path "$name" out)" ]; then
    echo "[$classes] PASS flake $name: built while another check did not; its output is $(store_path "$name" out)"
    count $classes
  else
    why=$(grep -F "$(store_path "$name" drv)" "$tmp/nix-build.log" | grep -m1 'error:' | cut -c1-300)
    echo "[$classes] FAIL flake $name (exit $code): ${why:-$(printf '%s' "$out" | tail -3 | cut -c1-400 | tr '\n' ' ')}"
    failed=$((failed + 1))
  fi
done
out=$(cd "$wt" && env -u NIX_PATH nix flake check --no-write-lock-file 2>&1); code=$?
if [ $code = 0 ]; then
  echo "[flake] PASS nix flake check: every check, package and app of the flake"
else
  echo "[flake] FAIL nix flake check (exit $code): $(printf '%s' "$out" | tail -3 | cut -c1-400 | tr '\n' ' ')"
  failed=$((failed + 1))
fi

if [ $failed -gt 0 ]; then word=FAIL; code=1
elif [ $skipped -gt 0 ]; then word=INCOMPLETE; code=2
else word=PASS; code=0
fi
echo "verdict: $word: $passed steps passed (structure $structure, schema $schema, compile $compile, runtime $runtime, model $model), $failed failed, $skipped skipped, at $rev"
exit $code
