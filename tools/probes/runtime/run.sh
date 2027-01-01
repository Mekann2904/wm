#!/bin/bash
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
here=tools/probes/runtime
out=${1:-/tmp/wm-probe-runtime}
mkdir -p "$out/work" "$out/home"
limited() {
  perl -e 'alarm shift; exec @ARGV or die "exec: $!"' -- "$@"
}
status() {
  printf '    exit=%d\n' "$1"
}

cc -O1 -o "$out/probe-r1-freopen" "$here/probe-r1-freopen.c" || exit 2
swiftc -O -o "$out/probe-r1-filehandle" "$here/probe-r1-filehandle.swift" || exit 2
cc -framework Foundation -fobjc-arc -O1 -o "$out/probe-r1-exception" "$here/probe-r1-exception.m" 2>/dev/null || exit 2
for mode in writer taker; do
  echo "R1  ./probe-r1-freopen work/r1.log 2000 $mode"
  "$out/probe-r1-freopen" "$out/work/r1.log" 2000 "$mode"
  status $?
  echo "R1  ./probe-r1-freopen work/r1.log 2000 $mode -fixed   (the daemon's cap since ftruncate replaced freopen)"
  "$out/probe-r1-freopen" "$out/work/r1.log" 2000 "$mode" -fixed
  status $?
done
echo "R1  ./probe-r1-exception work/r1-exc.log 3000"
"$out/probe-r1-exception" "$out/work/r1-exc.log" 3000
status $?
cc -framework Foundation -fobjc-arc -O1 -o "$out/probe-r1-split" "$here/probe-r1-split.m" 2>/dev/null || exit 2
echo "R1  ./probe-r1-split work/split.log work/split-other.txt"
"$out/probe-r1-split" "$out/work/split.log" "$out/work/split-other.txt"
status $?
echo "R1  ./probe-r1-filehandle work/r1-swift.log 3000   (three runs)"
for run in 1 2 3; do
  "$out/probe-r1-filehandle" "$out/work/r1-swift.log" 3000 >/dev/null 2>&1
  status $?
done

trace_sources=(Sources/WmCore/Model/{Geometry,MonitorInfo}.swift Sources/WmCore/Support/Trace.swift)
swiftc -package-name wm -o "$out/probe-r2-deadlock" "${trace_sources[@]}" "$here/r2-deadlock/main.swift" || exit 2
for mode in plain nested; do
  echo "R2  ./probe-r2-deadlock work/r2 $mode   (killed by SIGALRM, exit 142, if still running after 5 s)"
  rm -rf "$out/work/r2-$mode"
  HOME=$out/home limited 5 "$out/probe-r2-deadlock" "$out/work/r2-$mode" "$mode" 2>/dev/null
  status $?
done
swiftc -package-name wm -o "$out/probe-r2-count" "${trace_sources[@]}" "$here/r2-count/main.swift" || exit 2
echo "R2  ./probe-r2-count work/r2c"
rm -rf "$out/work/r2c"
HOME=$out/home limited 30 "$out/probe-r2-count" "$out/work/r2c"
status $?

cc -O1 -o "$out/probe-r3-block" "$here/probe-r3-block.c" || exit 2
echo "R3  ./probe-r3-block"
"$out/probe-r3-block"
status $?
swiftc -O -o "$out/probe-r3-spin" "$here/r3-spin/main.swift" 2>/dev/null || exit 2
echo "R3  ./probe-r3-spin work/r3   (three runs)"
for run in 1 2 3; do
  mkdir -p "$out/work/r3"
  limited 60 "$out/probe-r3-spin" "$out/work/r3"
  status $?
done
swiftc -O -o "$out/probe-r3-timeout" "$here/r3-timeout/main.swift" 2>/dev/null || exit 2
echo "R3  ./probe-r3-timeout"
limited 60 "$out/probe-r3-timeout"
status $?

cc -O1 -o "$out/probe-r4-signal" "$here/probe-r4-signal.c" || exit 2
echo "R4  ./probe-r4-signal"
"$out/probe-r4-signal"
status $?
cc -framework CoreFoundation -framework ApplicationServices -O1 -o "$out/probe-r4-cfrelease" "$here/probe-r4-cfrelease.c" || exit 2
echo "R4  ./probe-r4-cfrelease ; ./probe-r4-cfrelease release"
"$out/probe-r4-cfrelease"
status $?
"$out/probe-r4-cfrelease" release 2>/dev/null
status $?
cc -O1 -o "$out/probe-r4-forward" "$here/probe-r4-forward.c" || exit 2
for signal in SIGTERM SIGINT; do
  echo "R4  ./probe-r4-forward $signal work/r4/marker.txt"
  mkdir -p "$out/work/r4"
  "$out/probe-r4-forward" "$signal" "$out/work/r4/marker.txt"
  status $?
  echo "R4  ./probe-r4-forward $signal work/r4/marker.txt -fixed   (the daemon's signal set since SIGINT joined it)"
  "$out/probe-r4-forward" "$signal" "$out/work/r4/marker.txt" -fixed
  status $?
done
