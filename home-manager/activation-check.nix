# The activation's handover of a running wm, proved with stubs: the two blocks of four of the homes
# check.nix builds run with the wm and the launchctl they call pointed at the check's own scripts.
# Nothing is switched and no launchd is reached; the scenarios, and what each expects, are the
# script's. The pointing changes the call sites alone: the path `wm status` must report stays.
{
  pkgs,
  home-manager,
}:
let
  inherit (pkgs) lib runCommand bash coreutils diffutils jq;
  homes = (import ./check.nix { inherit pkgs home-manager; }).passthru;
  stubs = runCommand "wm-activation-stubs" { } ''
    mkdir -p $out
    ln -s ${./activation-check.sh} $out/wm
    ln -s ${./activation-check.sh} $out/launchctl
  '';
  # A home's two blocks, their tools pointed at the stubs.
  pointed =
    name:
    let
      wm = "'${homes.packages.${name}}/bin/wm'";
      sites = [ "${wm} status" "${wm} prepare-restart" "'/bin/launchctl'" ];
      at = [ "'${stubs}/wm' status" "'${stubs}/wm' prepare-restart" "'${stubs}/launchctl'" ];
    in
    [
      (pkgs.writeText "wm-handover" (
        lib.replaceStrings sites at homes.homes.${name}.config.home.activation.wmHandover.data
      ))
      (pkgs.writeText "wm-start" (
        lib.replaceStrings sites at homes.homes.${name}.config.home.activation.wmStart.data
      ))
    ];
  arguments = lib.concatMapStringsSep " " (
    name:
    "${name}=${homes.homes.${name}.config.home.activationPackage},${
      lib.concatStringsSep "," (pointed name)
    }"
  ) [ "example" "bare" "configured" "otherHost" ];
in
runCommand "wm-activation-check" { } ''
  export PATH=${lib.makeBinPath [ bash coreutils diffutils jq ]}:$PATH
  bash ${./activation-check.sh} --run ${home-manager}/lib/bash/home-manager.sh ${stubs} ${arguments}
  touch $out
''

