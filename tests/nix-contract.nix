# The contract of three builds against the committed snapshot: the usage, each command's exit status
# and check-config's answers of the plugin-free, the default and the fixture-plugin build. A build that
# changes an answer updates tools/contract-baseline.txt in the same commit. The binaries run under a
# home of their own, so no daemon is reached and nothing of the user's is read.
{ pkgs, bare, default, fixture }:
pkgs.runCommand "wm-contract-check" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 ${../tools}/contract-snapshot.py --compare ${../tools}/contract-baseline.txt \
    bare=${bare}/bin/wm default=${default}/bin/wm fixture=${fixture}/bin/wm
  echo "contract: the plugin-free, the default and the fixture-plugin build answer as the committed snapshot says" > "$out"
''
