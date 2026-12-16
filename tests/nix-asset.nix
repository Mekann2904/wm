# A path value of the settings goes into the store with its reference kept: the configuration the
# package carries names the store copy of the directory, never the checkout, and the copy is in the
# closure. In the sandbox what is in no closure is not there, so existence is the closure check.
{ pkgs, config }:
pkgs.runCommand "wm-asset-check" { } ''
  config=${config}
  if ! grep -q -- '-fixture-plugin"' "$config"; then
    echo "asset: the configuration names no store copy of the path value:" >&2
    grep -n 'directory' "$config" >&2
    exit 1
  fi
  for path in $(grep -oE '/nix/store/[a-z0-9]{32}-fixture-plugin' "$config" | sort -u); do
    if [ ! -d "$path" ]; then
      echo "asset: the configuration names $path, which is in no closure" >&2
      exit 1
    fi
    echo "asset: the configuration names the store copy of a path value, and the copy is there: $path" > "$out"
  done
''
