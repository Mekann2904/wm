# The TLA+ models of spec/, checked once per revision with the lock's TLC, on any system: every
# configuration ends as its name says. A `-fix` configuration (and FramePipeline's two) ends with no
# error; a `-bug` configuration violates the property its counterexample stands for, and says which.
# The models are checked against the state machines of the sources each names in spec/README.md; when
# one of those changes, its model or its counterexample changes with it, in the same commit.
{ pkgs }:
let
  spec = ../spec;
  rows = [
    [ "ScanLifetime" "lifetime-fix" "" ]
    [ "ScanLifetime" "lifetime-bug" "Error: Invariant FreshDiscovery is violated." ]
    [ "Reconcile" "reconcile-fix" "" ]
    [ "Reconcile" "reconcile-bug" "Error: Invariant Membership is violated." ]
    [ "FramePipeline" "frame" "" ]
    [ "FramePipeline" "frame-fs" "" ]
    [ "FocusCompletion" "focus-fix" "" ]
    [ "FocusCompletion" "focus-bug" "Error: Invariant NoStaleCompletion is violated." ]
    [ "Ring" "ring-fix" "" ]
    [ "Ring" "ring-bug" "Error: Invariant StoppedStaysHidden is violated." ]
    [ "WindowStrand" "strand-fix" "" ]
    [ "WindowStrand" "strand-bug" "Error: Temporal properties were violated." ]
    [ "GraftOrigin" "graft-fix" "" ]
    [ "GraftOrigin" "graft-page-bug" "Error: Invariant PageFits is violated." ]
    [ "GraftOrigin" "graft-bug" "Error: Invariant HomeWhenOnline is violated." ]
    [ "WorkspaceStore" "store-fix" "" ]
    [ "WorkspaceStore" "store-bug" "Error: Invariant NoGhost is violated." ]
    [ "StatePipeline" "state-fix" "" ]
    [ "StatePipeline" "state-bug" "Error: Invariant BlindSafe is violated." ]
  ];
  check =
    row:
    let
      module = builtins.elemAt row 0;
      cfg = builtins.elemAt row 1;
      violation = builtins.elemAt row 2;
    in
    ''
      log=${module}-${cfg}.log
      status=0
      tlc -config ${cfg}.cfg -deadlock ${module}.tla > "$log" 2>&1 || status=$?
      if [ -z "${violation}" ]; then
        if ! grep -qE 'No errors? ha(s|ve) been found' "$log"; then
          echo "spec: ${module} with ${cfg}.cfg does not end with no error (exit $status):" >&2
          grep -E '^Error|was violated|Completed in' "$log" | head -5 >&2
          exit 1
        fi
        echo "spec: ${module} with ${cfg}.cfg: no error ($(grep -oE '[0-9]+ states generated' "$log" | tail -1))"
      else
        if ! grep -qF '${violation}' "$log"; then
          echo "spec: ${module} with ${cfg}.cfg does not say: ${violation} (exit $status):" >&2
          grep -E '^Error|was violated|Completed in' "$log" | head -5 >&2
          exit 1
        fi
        echo "spec: ${module} with ${cfg}.cfg: the counterexample, ${violation}"
      fi
    '';
in
pkgs.runCommand "wm-spec-check" { nativeBuildInputs = [ pkgs.tlaplus ]; } ''
  # TLC writes its state directory next to the modules it reads, as it does from a checkout's spec/.
  cp -r ${spec} spec
  chmod -R u+w spec
  cd spec
  ${builtins.concatStringsSep "\n" (map check rows)}
  echo "spec: ${toString (builtins.length rows)} configurations of 9 models end as their names say" > "$out"
''
