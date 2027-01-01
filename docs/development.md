# Development

[Build and test](#build-and-test) · [Write a plugin](#writing-a-plugin) · [Find the right module](#layout) · [Debug window placement](#debug-window-placement)

## Build and test

From the repository root on macOS:

```bash
swift build -Xswiftc -swift-version -Xswiftc 5
"$(swift build --show-bin-path)/wm-diagnostics" --self-test
```

A successful run prints `model tests passed`. Only `wm-diagnostics` includes the test suites and benchmarks.

Nix summarizes successful checks and prints the full self-test log on failure. To see the full log on success, run `wm-diagnostics` as above or set `WM_VERBOSE_TESTS` on the Nix derivation:

```bash
nix build -L --no-link --impure --expr '
  (builtins.getFlake ("git+file://" + toString ./.)).packages.aarch64-darwin.default.overrideAttrs {
    WM_VERBOSE_TESTS = "1";
  }'
```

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

See [benchmarks.md](benchmarks.md) for recorded release-mode benchmark results and graphs.

Use a release build of `wm-diagnostics`. Start with `--bench` for the model, `--bench-scan` for window discovery, or `--bench-tick` for the engine loop.

Run `swift run -c release wm-diagnostics --bench-layout` to check tiling and measure column changes without moving real windows.
The 30-window fixture has 12 active tiles in four stacks. For two, three and four columns, the check expects 6, 9 and 12 visible tiles.
It excludes parked and floating windows, counts intersecting pairs (touching edges do not count), and reports the largest intersection in square points. Invalid or missing frames, unexpected counts and overlaps fail the run.

After one warmup per mode, five rounds alternate 2 → 3 → 4 columns.
`burst` runs 150,000 commands without pauses; `60hz` schedules 120 commands over two seconds.
Latency percentiles cover the synchronous engine command, not AX delivery or drawing.
CPU (100% = one core) and energy cover the whole round, including pacing.
`footprint_mib` is the diagnostics process's end footprint, not a peak; `delta_mib` is the change since the round started.
`avg_mw` uses the change in macOS process energy (`ri_energy_nj`) divided by wall time, not whole-device power. An unavailable or stationary counter reports `NA`.
Use the same build mode and power settings for comparisons.

### Two simulated 60 Hz displays

Run `swift run -c release wm-diagnostics --bench-dual` to sweep 36, 72, 144 and 288 windows on two `qhd` displays. To compare memory with a fresh process per size, build once and run:

```sh
swift build -c release --product wm-diagnostics
for scale in 1 2 4 8 16 32; do
  .build/release/wm-diagnostics --bench-dual --scale "$scale" || break
done
```

Each scale unit adds 12 active-workspace tiles per display, four floats and eight inactive-workspace tiles. Each display shows two to four columns of three tiles. Extra columns are parked, not drawn simultaneously. Before and after each size, the benchmark checks all three widths on both displays for missing, out-of-bounds or overlapping tiles.

`--display` picks the display shapes: `qhd` (2560 × 1440 points at 1×), `uhd` (3840 × 2160 at 1×) or `uhdHidpi` (1920 × 1080 at 2×, a 4K panel that looks like 1080p). Join two names with `+` for a mixed pair, as in `--display uhd+qhd`. The engine lays out points, so at a given window count the three shapes cost the same; pixels composited by WindowServer and the GPU are outside this benchmark and are what `perf-observe.py` measures on the hardware. Mixed shapes are a correctness check: the parked-window test once read the lower part of a taller display as parked when a shorter display stood beside it.

Each 60 Hz tick changes the column count on both displays. Every sixth tick also runs a reconciliation against a scripted catalog. After warmup, five two-second rounds report combined synchronous time per tick, process CPU, footprint and estimated energy. `over_budget` counts computations longer than 16.67 ms. `late` counts completions past the scheduled deadline, including late starts. `timeout_sets` counts writer timeout settings, not failures. The main run loop services callbacks between ticks. The fixture does not measure AX delivery, application drawing, GPU load or actual dropped frames.

### Observe the installed daemon

Find the display ID with `wm status`. Use a new output directory for each run:

```sh
python3 tools/perf-observe.py --monitor 1 --out /tmp/wm-observation --seconds 10 --repeat 5
```

The default run does not move windows. It alternates a control phase (no window
queries) with a WindowServer observer at 30 Hz. Keep the workspace unchanged.
Each JSON file contains raw timestamps, window IDs, owner PIDs and frame bounds,
but no titles. The executable path identifies the installed daemon, which may
differ from the checkout. The daemon CPU and power estimates use process counters.
WindowServer and application CPU include unrelated activity and are sampled over
the helper's process lifetime. The memory peak is the largest sample, not a high-water mark.

Only active tiled windows count. The observer clips bounds to the work area,
ignores one-point parking strips and reports null overlap metrics when fewer
than two tiles are comparable. Missing windows invalidate the run. The duration
estimate holds each observation until the next sample. Short overlaps can be missed.
These are WindowServer rectangles, not presented pixels or display frame rates.

**Optional, moves real windows:** add `--columns 2 --hz 60` on a disposable
workspace with enough columns to cause a visible change. The tool restores
the original column count, not focus or viewport. Do not interact during the run.
Latency starts before CLI launch and ends at the first or last observed geometry
change, requiring a stable final 200 ms. Null latency means the transition could
not be verified. Sampling gaps bound the resolution. Test the analysis with
`python3 tools/test_perf_observe.py`.

`--bench-overview 2` opens the overview twice on the primary display. `--bench-overview-live` runs a deterministic live-rendering and window-move benchmark across 30 windows on two displays (measuring live frame arrivals, idle refreshes, live column resizes, drag previews, cross-workspace drops through 1:1 image verification, capture buffer copy/scaling, and a 30 Hz session). `--bench-capture 10 2` streams ten test windows for two seconds. Capture tests need Screen Recording access through [launch-trusted.sh](../tools/launch-trusted.sh).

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
3. Regenerate the plugin registrations and their test suites. Run these commands without `WM_PLUGINS` or `WM_BAR` set:

```sh
python3 tools/plugin-list.py --write
python3 tools/plugin-list.py --check
```

4. Run the [self-tests](#build-and-test) and `python3 tools/layer-gate.py`. Commit the changed registration files with the plugin.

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
