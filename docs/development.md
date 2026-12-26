# Development

[Build and test](#build-and-test) · [Write a plugin](#writing-a-plugin) · [Find the right module](#layout) · [Debug window placement](#debug-window-placement)

## Build and test

From the repository root on macOS:

```bash
swift build -Xswiftc -swift-version -Xswiftc 5
"$(swift build --show-bin-path)/wm-diagnostics" --self-test
```

A successful run prints `model tests passed`. Only `wm-diagnostics` includes the test suites and benchmarks.

| Goal | Command |
|---|---|
| Build with the pinned Nix dependencies | `nix build .#default` |
| Build without plugins | `nix build .#minimal` |
| Run static checks before committing | `bash tests/gates.sh` |
| Check all flake outputs | `nix flake check` |
| Verify a clean revision on macOS | `bash tests/verdict.sh` |

The [verdict script](../tests/verdict.sh) runs against HEAD in a detached worktree. Exit 0 means all checks passed, 1 means a failure, and 2 means the run was incomplete or refused.

### Test on a live desktop

Model tests do not exercise real Accessibility or ScreenCaptureKit calls. Run the [runtime scripts](../tests/) with an unlocked session and `wm` on your PATH. Set `WM_CLI` to test another binary.

| Scenario | Script |
|---|---|
| Restore state after restart | `tests/runtime-restart.sh` |
| Recover after unlocking | `tests/runtime-recovery.sh` |
| Switch native Spaces | `tests/runtime-spaces.sh` |
| Check for windows crossing displays | `tests/runtime-neighbour-bleed.sh` |
| Measure placement on a display | `tests/runtime-place-latency.sh --monitor DISPLAY_ID` |

Some scripts require kitty or a second display. Exit 2 means the script could not run.

### Benchmarks

Use a release build of `wm-diagnostics`. Start with `--bench` for the model, `--bench-scan` for window discovery, or `--bench-tick` for the engine loop.

`--bench-overview 2` opens the overview twice on the primary display. `--bench-capture 10 2` streams ten test windows for two seconds. Capture tests need Screen Recording access through [launch-trusted.sh](../tools/launch-trusted.sh).

## Writing a plugin

Start with the [fixture plugin](../tests/fixture-plugin/). Each plugin lives in `plugins/<Name>/` and builds as a separate Swift module.

| Path | Purpose |
|---|---|
| `plugin.json` | Name the daemon and bar entry types. Use `null` for the unused one. |
| `Plugin.swift` | Implement `WmPlugin`, `BarPlugin`, or both. |
| `Tests/` | Keep self-tests and benchmarks out of the shipped binary. |
| `Assets/` | Store SVGs. Run `python3 embed-svg.py --write` after changes. |
| `integrations/` | Install files under `share/wm/<Name>/integrations/`. |

### Add a daemon command

In `plugin.json`, name the entry type:

```json
{"entry": {"daemon": "Feature", "bar": null}}
```

In `Plugin.swift`, declare the command. This example returns success without changing the layout:

```swift
import WmCore

public final class Feature: WmPlugin {
    public init(context: PluginContext) {}

    public static let commands: [PluginCommandSpec] = [
        Feature.make("tabs:toggle", on: Feature.self) { _, _ in .success() }
    ]

    public func start() {}
}
```

Plugins can import `WmCore` and `WmWidgets`, not the kernel or other plugins. Keep state in `Feature`. Use `context.host` for window operations and `context.settings` to read your plugin’s settings.

### Register and test the plugin

1. Add tests under `Tests/`. Register them in an `extension Feature: PluginSelfTests`. See the [fixture tests](../tests/fixture-plugin/Tests/).
2. Add the module name to the built-in list in the [README](../README.md#four-ways-to-take-it).
3. Refresh SwiftPM’s directory list and regenerate the installed plugins:

```sh
swift package purge-cache
python3 tools/plugin-list.py --check
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
```

4. Run the [self-tests](#build-and-test) and `python3 tools/layer-gate.py`. Commit the generated Swift file with the plugin.

For an external plugin, use `pluginSources` instead of adding it to this repository. See the [Nix examples](../README.md#four-ways-to-take-it).

### Plugin lifecycle

- **Daemon:** The daemon creates plugins in selection order, calls `start()`, then `prewarm()`. On configuration changes, `reload(context:)` receives the new settings.
- **Bar:** The bar process calls `makeItem(for:)` for each slot before `start()`. It stops plugins in reverse order.
- **Shutdown:** After `stop()`, the host releases shortcuts, input handlers, and floating-window claims.

See the [lifecycle diagrams](design.md#diagrams) and [plugin API](../tools/plugin-api.tsv).

## Layout

| Module | Responsibility |
|---|---|
| `WmCore` | Layout math, configuration, and plugin contracts |
| `WmKernel` | Workspaces, focus, and frame delivery |
| `WmDarwin` | Accessibility, Spaces, and screen capture |
| `WmRuntime` | Daemon startup, commands, and input |
| `WmBarHost` and `WmWidgets` | Status bar and shared UI |
| `WmSelfTests` | Test helpers and core suites |

See the [file index](files.md#directory-files-and-roles) or follow [one command through the system](design.md#from-input-to-frame).

## Debug window placement

After a command, inspect `delivery` in `wm status`:

| Field | Meaning |
|---|---|
| `settling` | An animation, slide, or pan is still in progress. |
| `outstanding` | Windows waiting for a write or verification. |
| `unplaced` | Windows that resisted placement, with the reason. |
| `gaveUp` | Window IDs for which the engine stopped retrying. |

Wait until `settling` is false and `outstanding` is empty. If `gaveUp` contains IDs, inspect `unplaced` rather than polling again.
