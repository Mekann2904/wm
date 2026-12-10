# Development

This file is for people changing `wm`. It builds two ways, `swift build -Xswiftc -swift-version -Xswiftc 5` and `nix-build`, and nix's `checkPhase` runs the gates below. Users read the [README](../README.md).

## Build and test

### self-test

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./default.nix {}'
```

`wm-diagnostics --bench`, `--bench-scan`, `--bench-probe`, `--bench-tick`, `--bench-status`, `--bench-decoration`, `--bench-frontmost`, `--bench-trace`, `--bench-overview <hold seconds>` and `--bench-capture <windows> <hold seconds>` measure a release build, `--bench-ring-edge` checks the ring's panel and pixels where a window sits at a screen's edge or under a window above it, through a screen capture (so it runs through `tools/launch-trusted.sh`), and `--bench-ring-grow` reads the layers Core Animation holds after the window the ring wraps is resized. `BENCH_ROUNDS=n` repeats `--bench` in one process so `sample` can profile it. `--bench-overview` opens the real overview on the primary display over the 30-window fixture twice, holds and closes each, and prints the milliseconds from each `open()` to its reveal, return and Core Animation commit, and the physical footprint before any prewarm, right after it, `min(1, hold/2)` seconds after the first open and two seconds after the second close, so the prewarm's allocations stay out of the number labelled before the open. `--bench-capture` streams floating panels, which a tiler leaves alone, while they redraw at the frame interval, through the capture path alone, and prints the footprint and frame count through the hold; it needs the screen recording grant, so it runs through `tools/launch-trusted.sh`. The hold shows a real `.screenSaver` panel on the primary display; a 20 ms timer keeps the panels ignoring mouse events so a click reaches the window under them, but the panel still calls `makeKey`, and this mode does not measure the key window. The bench modes keep trace and state in a temporary directory of their own, so they trace only under `WM_TRACE`. The installed binary links neither the suites nor the bench. The output is one line, `model tests passed`; AX and ScreenCaptureKit behaviour is checked by hand. Bar suites (`Sources/WmSelfTests/Bar/`) are called through `barSuites()` of the generated `OptionalSuites.swift`, empty without a plugin. In a checkout, `swift build && "$(swift build --show-bin-path)/wm-diagnostics" --self-test` runs the same suites and the plugins'.

Check the pi extension's report shape in the plugin of your own repository, at `integrations/pi-agent-state.ts`. `--config PATH` is read only as the leading pair of arguments.

### runtime tests

```bash
tests/runtime-snapback.sh
tests/runtime-recovery.sh
tests/runtime-restart.sh
tests/runtime-spaces.sh
tests/runtime-place-latency.sh
tests/runtime-fullscreen.sh
tests/runtime-panel.sh
tests/runtime-wallpaper.sh
tests/runtime-pan-bleed.sh
tests/runtime-neighbour-bleed.sh --monitor DISPLAY_ID
tests/runtime-grid-off-focus.sh
```

Each runs from the package root, needs `wm` on `PATH` (`WM_CLI` overrides), and exits 2 when it cannot run: no `wm`, a locked screen, no kitty, too few displays. `runtime-place-latency.sh` also needs kitty, kitten and `--monitor DISPLAY_ID` on two or more displays, and uses a 100 ms budget (`TILING_MS`). `runtime-pan-bleed.sh` needs two displays and a monitor with more columns than visible; it shows `wm pan +1` and `-1` through the glide and exits 1 on a single sample of a layer 0 window on the neighbour. `runtime-neighbour-bleed.sh` needs kitty, covers pan, column count, column swap, workspace switch and move, open and close, panel, overview and focus, and runs once per connected display. `runtime-grid-off-focus.sh` needs two displays (the first two by default, or `--off` and `--on`), a trace enabled in the daemon's directory and a shell trusted for Accessibility, counts the raises of the off-grid workspace while the pointer dwells on a tiled window of the other display, and exits 2 when that window never takes focus or no window of the off-grid workspace is on screen clear of the tiled display. `SessionSight` forbids a locked session, so `runtime-recovery.sh` checks following after unlock and `runtime-restart.sh` the structures carried across `prepare-restart`.

### development loop

SwiftPM cannot see above the package root, so symlink the plugin into `plugins/<Name>`.

```sh
ln -s ~/cfg/wm-plugins/Tabs plugins/Tabs
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
swift package purge-cache && swift build && "$(swift build --show-bin-path)/wm-diagnostics" --self-test
git checkout Sources/CLI/InstalledPlugins.swift && rm plugins/Tabs
```

With no selection, `plugin-list.py` takes every directory under `plugins/` (symlinks included). `Sources/CLI/InstalledPlugins.swift` is committed and generated; a nix build compares it with `plugins/` every run, so the last line restores both: leave a tracked file or a symlink, never both.

### release

A release is a nix call. To build this checkout with one plugin of your own:

```sh
nix-build -E 'with import <nixpkgs> {}; callPackage ./default.nix { pluginSources.Tabs = ./wm-plugins/Tabs; }'
result/bin/wm usage
```

`plugins = []` builds the core alone, without the status-bar host; `plugins = [ "Tabs" ]` builds one external plugin; and both in one list build too. `verify.nix` holds the verification matrix as derivations: `minimal`, `default`, `fixture` (`plugins = [ "Fixture" ]` from `tests/fixture-plugin`; the plugin claims a second transition provider and a replacement overview, and its suite runs both on a real engine), `personal` (the built-ins plus `pluginSources` and `settings`) and `matrix`, the probe over the first three. A deployment requires `matrix` and `personal` in its build (home-manager: `home.checks`): a red cell blocks the switch, and nix reuses a cell's output while the pin stands. Send `prepare-restart` before switching generations: parked windows come back through `shutdownRestore`, even on SIGTERM.

`tools/concurrency-warnings.py --out DIR` splits `-strict-concurrency=complete` SIL diagnostics per line, file and summary (`-typecheck` skips the isolation checks). `@MainActor` is not yet complete.

`python3 tools/machine-census.py DISASSEMBLY` reads `xcrun otool -tvV` output through `xcrun swift-demangle` and gives one row per function: its instruction count, its transfers by class (ARC, exclusivity, allocation, witness table, bridging, Objective-C and CoreFoundation, CoreGraphics geometry, the AppKit and SkyLight entry points, own, other system, unnamed, indirect and tail) and its twelve most-called targets. `calls` counts `bl` and `blr`, while `tail_b` counts the `b` that leaves the function. `--summary` gives the whole-binary totals, `--functions REGEX` selects by demangled name, `--top` with `--sort` ranks, `--tsv` writes the rows, `--own` overrides the modules that count as own (by default `WmCore`, `wmPlugin` and every directory under `plugins/`), and `--self-test` checks every class and one row's arithmetic on a fixture.

## Gates

`checkPhase` runs:

- `python3 embed-svg.py --check` compares each plugin's `Assets/*.svg` with the committed `EmbeddedBarAssets.swift`, under `plugins/<Name>`, else `external/<Name>`. `--write` writes only under `plugins/`.
- `python3 tools/layer-gate.py` turns each module's SIL and written type names into directory references and fails when one points up the order `Model, Support, Spaces, Windows|Persistence, Contract, Bar, Engine, UI, Daemon|WmSelfTests, Plugins, CLI` outside the pairs of `tools/layer-baseline.tsv`. `Plugins` is the reserved rank of plugin directories, where naming another fails as `plugin A uses plugin B`. Delete a baseline line once its pair is gone. It also refuses a copy that names `Engine` or `Launcher.Feature` from `Model/`, or `Launcher.Feature` from `Wallpaper/`.
- `python3 tools/readme-tables.py --check` checks that the table below lists every file of `Sources/`, `plugins/` and `tests/` once, that README's configuration table matches the keys of `Config.swift` and of the `PluginSettings` accessors under `plugins/`, that every link resolves, and that README is at most 22528 bytes and this file 40960. `--write --config DIR` rewrites the key table (DIR from `tools/config-usage.py --out`). `--self-test` runs the same rules on fixtures.
- `python3 tools/nix-settings.py --check` fails when `wm-settings.nix` differs from a fresh generation out of the key table of `Config.swift` and the `plugins/` accessors. Run it with `--write` when adding a key or a plugin, or changing a default or a range.
- `python3 tools/apple-api.py --check` gives every SDK constant one disposition: a `handled` row's evidence file uses that constant, a `covered` row names a `handled` constant, and product files spell no SDK value as a string. `--update` re-copies the constants when the SDK changes.
- `python3 tools/plugin-api.py --check` regenerates `tools/plugin-api.tsv` by text scan and compares it (`--write`); `--self-test` checks the scan and the comparison on a fixture tree.
- `python3 tools/transition-scope.py --check` fails when a plugin that implements `TransitionExtension` calls `applyFrame`, `dispatchFrame` or `raise` on anything but its `operation`: every frame and raise of a transition goes through the `TransitionOperation` the kernel handed over, so the kernel can refuse it once it ended the transition. It reads source text and holds the receiver to that name, under `plugins/`, `tests/fixture-plugin` and `external/`; `--self-test` checks the scan on a fixture tree.
- `python3 tools/boot-list.py --check` lists what the daemon's boot names outside its floor (the engine, the IPC server, input, the plugins) and fails on a use without a row in `tools/boot-list.tsv`, a stale row or an `UNREVIEWED` one; `--write` adds rows as `UNREVIEWED`.
- `python3 tools/layout.py --self-test` checks the unit mapping the other gates share.

The phase then probes the gates: a constant with no disposition, a `Model/` file naming `Engine` or `Launcher`, plugin `Wallpaper` naming plugin `Launcher`, five boundary probes against `modules/api` alone (`Engine`, `DaemonMain`, `Launcher`, `Observers.send`, `BarStyle`), the compile of `tests/fixture-plugin/` against it, the symbol checks (`wm` links no `WmSelfTests`; a plugin-free `wm` refuses `bar`), `wm check-config` on an unclaimed section, no file, an empty file and a claimed key, and the `--self-test` of `apple-api.py` and `plugin-api.py`.

These gates are local, and `checkPhase` does not run them:

- `python3 tools/config-render-check.py` compares the render of `settings` in `tests/nix-config-fixture.nix` with the literal in `SelfTestConfigRender.swift`, and checks that each `refused` entry fails with its key path. `--write` rewrites the literal. Needs `nix-instantiate`.
- `python3 tools/window-managers.py --check` builds the tables and five diagrams of `docs/other-window-managers.md` from three TSVs (`--write`). `--verify-source <project>=<dir>` checks a `path:line` in that commit.
- `python3 tools/diagrams.py --check --pele PATH` checks each `docs/diagrams/*.mmd` against its committed SVG, and that no SVG lacks a source or a `docs/*.md` that shows it. `--write` redraws (pele is `tools/pele.nix`).
- `bash tests/bench-isolation.sh` runs each bench mode under a fake home that carries the trace marker, requires `--bench-overview` to hold an open panel and to have decoded a picture at prewarm, and fails when the content hash of the daemon's directory under that home changes. It builds a release `wm-diagnostics` unless given the binary.
- `bash tests/nix-minimal-core.sh` checks the minimal-core matrix over three builds (`plugins = []`, the default, and `plugins = [ "Fixture" ]` from `tests/fixture-plugin`; three output paths skip the builds, as `verify.nix` runs it as `matrix`). The nine features moved out of the core (active border, bar, drop indicator, overview, transitions, input profile, `measure-corners`, maximize, zen) must have no symbol in the plugin-free binary and one in the default; `fullscreen`, `zen`, `measure-corners` and `overview` must exit 2 there and appear once in the default `usage`; `fixture:ping` must appear only in the external build; no build may link the self-test module. It prints the three binary sizes.

## Writing a plugin

A plugin is one directory and the one Swift module it makes (the directory name is the module name). The bar is core, in `Sources/WmCore/Bar/`, present only in a build with at least one plugin; it is not a plugin. The entry is the single `public final class Feature` in `Plugin.swift`, conforming to `WmPlugin` (daemon half), `BarPlugin` (bar half) or both, as `tools/plugin-list.py` requires. State belongs to `Feature` and engine operations go through `PluginContext.host` (`PluginHost`), a handle the daemon hands a plugin in `init(context:)` and `reload(context:)`. The smallest example is `tests/fixture-plugin/`.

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

### What the compiler refuses

Plugin modules compile against `modules/api` (`WmCore`, `WmSelfTests`) alone, and other plugins land in `modules/plugins/`, so kit internals such as `Engine` do not exist after `import WmCore` (`cannot find type 'Engine' in scope`) and a plugin cannot import another (`no such module 'Launcher'`). `checkPhase` checks both, and that `tests/fixture-plugin/` compiles against `modules/api` alone.

`tools/plugin-list.py --check` closes what only text can, on every Swift file of both roots:

- exactly one `public final class Feature` in `Plugin.swift`, conforming to `WmPlugin`, `BarPlugin` or both; one conforming to neither is refused with file and line.
- no `@testable` and no `@_spi` (`WmCore` compiles with `-enable-testing` for `WmSelfTests`).
- no declaration of `audience` `cli` (`App` and its members), the CLI entry the compiler would otherwise show a plugin.

A plugin sees the rows of `tools/plugin-api.tsv` whose `audience` is `plugin`: one row per public declaration and member of the two modules, so the diff between two versions is the migration cost. In a build tree, `plugin-list.py --check` resolves each name under `plugins/<Name>` and `external/<Name>`, and a plugin left out is linked nowhere, so its commands appear in neither `usage` nor dispatch.

### The order the daemon calls

- `init(context:)` in `DaemonDelegate.init`; `context` holds `config`, `host` and `settings`, and chords are registered here.
- `start()` in list order from `applicationDidFinishLaunching`, `prewarm()` 0.1 s after launch, `stop()` in reverse in `stopServices`, `reload(context:)` on every `reload-config`.

A command is declared in `static let commands: [PluginCommandSpec]` with `Feature.make("usage", on: Feature.self) { feature, args in ... }`. Its name, the first word of `usage`, is `<plugin>:<verb>`: `<plugin>` is the public name (`Wallpaper` becomes `wallpaper`), `<verb>` a non-empty run of lowercase letters, digits and `-`. Core command names have no `:`, and a plugin cannot use one. `DaemonDelegate.init` registers the installed plugins' commands through `engine.add(command:owner:)` into `PluginCommands`, then calls each `init(context:)` under `engine.serving(<plugin>)`. A name that breaks a rule, and a second registration, gets one stderr line (plugin, usage, rule); the plugin runs without that command.

Chords work the same way: `context.host.add(chord: PluginChordSpec(keyCode:modifiers:request:isEnabled:))` in `init(context:)`, where `keyCode` is a Carbon `kVK_…` and `modifiers` a `ChordModifiers` (`command`, `alternate`, `control`, `shift`, matched exactly against the event flags). A chord on the Eisu key (key code 102, the hold key), or one with an earlier owner, is refused with one stderr line (owner, chord, rule; both owners and commands when taken). `add(chord:)` outside construction is refused. Lookup runs through `[binds]` first and plugin chords second, and `[binds]` may name an installed plugin's command, with or without a chord. The core's default chord table is empty; the chords shipped here are the `input-profile` plugin's table.

Holds, pointers and Option taps use one registry each. `add(hold: PluginHoldSpec(keyCode:window:request:))` holds one modal key: pressed without modifiers, `request(keyCode)` answers each keyDown, and releasing it unused within `window` seconds replays the tap. `add(pointer: PluginPointerSpec(modifiers:wheelAllowsShift:clickAllowsShift:wheel:click:))` holds wheel and left/right click, consumes them only when the modifiers match, and passes the step count and (right or Shift) to `wheel`/`click`. `add(optionTap: PluginTapSpec(count:request:isEnabled:))` counts double and triple Option taps and sends that plugin's `request` per `count`; only 2 and 3 are allowed, `isEnabled` runs on every hand-over, and false sends nothing (`Launcher` takes `launcher:double-tap` and `launcher:triple-tap`). Each registry has one owner; a second, or an `add` outside construction, is refused with one stderr line. A key with no spec reaches the app unchanged, and `[binds]` still applies.

The extension points (`LayoutExtension`, `InputExtension`, `TransitionExtension`) and the overview have one owner: `claim(layoutExtension:)`, `claim(inputExtension:)` and `claim(transitionExtension:)` return `Bool`, `claim(overview:)` the source the outlet reads through; the second claimant is refused by type name on stderr.

A floating window is a claim per owner: `claimFloatingWindow(_:)` and `releaseFloatingWindow(_:)` set and drop this plugin's claim. A claim outlives `stop()` and `start()`, so only the plugin's own release clears it.

### Showing a plugin in the bar

When `Feature` also conforms to `BarPlugin`, the `bar` process builds it too. Its `BarContext` holds only `settings` (the bar has neither engine nor `host`).

- `init(context:)` in `BarMain.run`, after `Config.load`, in composition-root order; `context.settings` is the `[plugin.<name>]` cursor.
- `makeItem(for:)` once per slot: `.center` and `.leading` per display; `.body`, `.heading` and `.section` per popup opening.
- `start()` after the panel is built, in order, and `stop()` in reverse.

An item is an `NSView` with `extent` (a width, except `.section`, where it is a height), `onExtentChanged`, `popupTitle`, `press(_:at:)`, `shown()` and `hidden()`. `popupTitle` is the icon and label of the title strip (`PopupTitle`), nil by default; the title is the first one among `.body` items, else among `.heading` and `.section` items (`PopupView.title`). An item of `extent` 0 is not placed, and `onExtentChanged?()` lays its surface out again. A display rebuild and a popup reopening call `makeItem(for:)` again, then `hidden()` on the old item. `press(_:at:)` gets a point in the item's own coordinates; the strip delivers both clicks, the popup only the left one. `.center` sits at the strip's centre, only the first plugin's item is placed, and its `extent` is twice the label's hit width; a press on its frame toggles the popup. `.body` is the popup's left column; the popup is 44 pt of title strip plus that `extent`, or, with no `.body`, the stacked `.section` heights (`BarGeometry.popupHeight`). A `.section` that does not fit is dropped, and a popup with neither `.body` nor `.section` has no column and does not open. The `.leading` column's right edge is 8 pt inside the centre slot's left edge (or the notch's). The bar has no built-in item: the five slots fill in plugin order from plugin items alone.

Commands run in the daemon, so a `BarPlugin`-only plugin cannot have them. Without a plugin there is no `bar` host, and `bar` exits 2 as an unknown command. The default order puts `BarClock`'s clock and calendar body there.

### A bar plugin outside this repository

`pluginSources.<Name>` takes a bar plugin from outside the repository. The directory holds what `plugins/<Name>/` does: `public final class Feature: BarPlugin` in `Plugin.swift`, its `BarItem`s (which slot each takes is `makeItem(for:)`'s choice) and a generated `EmbeddedBarAssets.swift`. `python3 embed-svg.py --write` writes only under `plugins/`, so an outside plugin commits its own; `--check` reads `external/<Name>` when `plugins/<Name>` is not a directory, and a plugin dropped from `plugins/` drops its line from `TARGETS`. The install rule of [Use with nix](../README.md#use-with-nix) copies `external/<Name>/integrations/` to `share/wm/<Name>/integrations/`.

### self-tests for a plugin

A plugin's self-test is a free function in its directory (`func name(_ test: inout SelfTest)`) listed in `extension Feature: PluginSelfTests { static let selfTests: [SelfTestSuite] }`. `wm-diagnostics --self-test` runs them after the core suites (`SelfTest.run(pluginSuites:)`), and they build as a suite-only module that never enters the product module. Put a suite on the side that owns the policy: the shipped chords and the Eisu hold keys are in `plugins/InputProfile/SelfTestInputProfile.swift`, while the core `SelfTestKeyBindings.swift` and `SelfTestEngine.swift` hold only `[binds]` resolution and the pass-through when no spec exists. An `extension SelfTest` in a plugin directory belongs to `WmSelfTests`, so naming a plugin type there fails the layer gate as `WmSelfTests uses <Name>`.

### Adding a plugin to this repository

1. Make `plugins/<Name>/` with `public final class Feature: WmPlugin` in `Plugin.swift` (plus `BarPlugin` for a bar item, both for both).
2. Run `swift package purge-cache`: SwiftPM's manifest cache is keyed on `Package.swift` and does not see a new directory (a nix build re-evaluates, so it needs nothing).
3. Regenerate and commit `Sources/CLI/InstalledPlugins.swift` with `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift` (no selection, so every directory under `plugins/`).
4. Check with `python3 tools/layer-gate.py` (the `Plugins` rank: no plugin uses another), `python3 tools/plugin-list.py --check` and `swift build`.
5. Build the matrix: `nix-build -E 'with import <nixpkgs> {}; callPackage ./verify.nix {}' -A matrix`, and with `pluginSources.<Name> = ./path` and `settings` for `-A personal`, which takes what a deployment passes.

## Layout

`Sources/WmCore/` is one folder per feature. Self-tests are in `Sources/WmSelfTests/`, the CLI in `Sources/CLI/`, and a plugin is a folder under `plugins/` that nix's `plugins` argument selects at build time (an outside plugin is copied to `external/<Name>/`). The modules are `WmCore`, `WmSelfTests` and one per plugin. `Package.swift` scans `plugins/` for its plugin targets, and the nix build compiles only the selected plugins into one binary. `WmSelfTests` reaches internals with `@testable import WmCore`, and `CLI/` depends on both and on the selected plugins.

The left cell names a directory; each file is written by its name inside it.

| Directory | Files and roles |
|---|---|
| `Model/` | `Geometry.swift` basic `Point`/`Box` types and predicates. `Model.swift` column model: state, insertion, page math. `Audit.swift` invariant vocabulary, policy-free `layoutShape`. `OverviewModel.swift` card and transition geometry. `Bezier.swift` bezier curve: control points and baked evaluation. `MonitorInfo.swift` monitor ids, work areas, screens, bar height. `Presence.swift` presence decisions; mass vanish held 3 rounds. |
| `Support/` | `Config.swift` lenient TOML parser, core key table, validation. `SettingsDocument.swift` parse issues and config loading. `PluginSettings.swift` cursor a plugin reads its section with. `PluginState.swift` file a plugin persists its state in. `BorderDrawing.swift` the border two plugins draw around a preview. `InteractionLatencyPolicy.swift` breakdown of the 100 ms budget. `Ipc.swift` JSON lines over a unix socket. `SingleInstance.swift` one instance through `primary.lock`. `Trace.swift` trace seam, 8 MB × 3 rotated generations. `Observers.swift` event types plugins subscribe to. `WallpaperCache.swift` decoded wallpaper cache. `IpcMessage.swift` the IPC name, its request and answer.
| `Spaces/` | `WorkspaceStore.swift` monitor × workspace membership and snapshots. `WorkspaceAudit.swift` invariant tags of the workspace class. `WorkspaceStoreAudit.swift` monitor × workspace shape and owner audit. `NativeSpaceTopology.swift` native Space reads; projection checks. `NativeSpaceSession.swift` boot UUID and WindowServer lifetime evidence. `SessionSight.swift` session availability; a lock must not break the model. `SpaceSight.swift` native Space recognition; stamps window membership. |
| `Persistence/` | `StatePersistence.swift` saves and restores the whole model (`state.json`). `StatePersistenceMigration.swift` decodes older snapshots into `Snapshot`. |
| `Windows/` | `AXKernel.swift` window enumeration, identity, intake; per-PID AX lane. `WindowCatalog.swift` window scan ledger: frame delta, intake, floating. `WindowObserver.swift` AX notifications, echo removal, destroy checks. `Capture.swift` per-window SCStream while an overview is open. `OverviewCapture.swift` a window's picture stream as the overview draws it. `PermissionBroker.swift` broker app of the TCC grants; grant pane, missing text |
| `Contract/` | `Plugin.swift` daemon plugin protocol and `PluginHost`. `Extension.swift` single-owner extension points. `Transition.swift` transition port: publication, slide, cover. `LayoutOverride.swift` layout override port: pin, frame, fill, release, carry. `Parking.swift` parking corners and automatic choice. `Chord.swift` chords, modifiers, plugin chord specs. `Hold.swift` plugin hold layer (a modal key). `KeyNames.swift` key names and chord text. `Pointer.swift` plugin wheel and click specs. `WindowDecoration.swift` window decoration observation port. `BarItem.swift` bar item protocol, slots, press. `BarPlugin.swift` bar plugin protocol and `BarContext`. `BarHost.swift` bar host protocol and `PluginTable`. `DropTarget.swift` where a dragged window lands. `Overview.swift` the overview's seam: kernel outlet, overview source, card. |
| `WmCore/Bar/` | `BarGeometry.swift` pure bar layout: slot and popup frames, notch. `StatusBar.swift` the `bar` host: strip, popup, slot layout. |
| `Engine/` | `CornerRadius.swift` corner radius: default, override, server. `Engine.swift` core: the model's single owner. `EngineAdmission.swift` destination authorisation shared by intake paths. `EngineAudit.swift` engine-wide invariant audit. `EngineContextWork.swift` display context lifetime and deferred work. `DropTargets.swift` the landing-slot report: bodies, clear, re-entry guard. `EngineCreatedPlacement.swift` where a new window lands. `EngineDisplays.swift` display rebuild, runtime ids, geometry. `EngineEvents.swift` AX event intake and new-window admission. `EngineFocus.swift` engine-initiated focus and its authorisation. `EngineFocusSelection.swift` visibility and selection scope on the model. `EngineGestures.swift` native drag/resize preview, release, landing report. `EngineGrid.swift` grid off and on: kept layout, landing, where a window joins. `EngineMutation.swift` maps publication refusal to a command result. `EngineNativeFullscreen.swift` native fullscreen detection, probe, return. `EngineNavigation.swift` workspace switch, pan, window move, column density. `EngineOverview.swift` the overview's asks to its outlet and the status JSON. `EnginePanel.swift` side panel dock: open, close, reservation. `EnginePersistence.swift` `state.json` save, restore, handover. `EnginePins.swift` layout override registry: resolve, release, fill. `EnginePlacement.swift` tiled/floating transitions and new-window insert. `EnginePublication.swift` frame writes, settle, refusal; pending reveals. `EngineReconcile.swift` two-second reconcile and drift heal. `EngineRecovery.swift` record recovery and parked-window repair. `EngineSlide.swift` publication and cover landing via the transition port. `EngineSpace.swift` workspace groups per (display, Space): park, restore. `EngineWindowTransfer.swift` placement of a window moved between displays. `EngineSelection.swift` solitary layout pin: select, publish, release. `EngineStacking.swift` restores stacking after a raise: floating, prompts. `FocusArbiter.swift` focus intents and the activation echo guard. `FrameApplier.swift` frame write ownership, retries, probes. `KeyBindings.swift` `[binds]` resolution. `LayoutPublication.swift` layout publication generations. `Parker.swift` corner parking and monitor ownership. `PluginChords.swift` plugin chord registry. `PluginHolds.swift` plugin hold registry. `PluginHost.swift` plugin entry to the engine: registries, claims. `PluginPointers.swift` plugin pointer registry. `PluginTaps.swift` plugin Option tap registry. `SuspendedDisplays.swift` displays whose publication is paused and why. `WindowChangeInterpreter.swift` external move/resize meaning; input burst delay. `WindowDecorationObserver.swift` implements the decoration port. |
| `UI/` | `InputController.swift` event tap input: key, wheel, click; hold replay. `KeyMap.swift` chord lookup order. `OptionTapWatch.swift` Option tap counting (pure). `SidePanelButton.swift` edge toggle strip. |
| `Daemon/` | `App.swift` the entry the CLI calls. `ConfigurationReview.swift` the configuration's issues. `DaemonMain.swift` composition root of `daemon`. `Invocation.swift` argument parsing. |
| `WmSelfTests/` | `SelfTest.swift` the suite types and their checks. `Footprint.swift` the physical footprint the benches print per phase. `SelfTestAudit.swift` witness and reachability per invariant. `OptionalSuites.swift` generated entry of the bar suites; empty without a host. `ScriptedTransitions.swift` scripted double of the transition port and its clocks. `SelfTestBorder.swift` frame delivery, hover, overview sidebar rules. `SelfTestCapsLock.swift` Caps Lock consumption. `SelfTestConfigIssues.swift` gate of the lenient parse. `SelfTestConfigRender.swift` settings text render and the `--config` gate. `SelfTestContract.swift` plugin view without `@testable`. `SelfTestDecorationEvents.swift` pointer and focus changes reach the decoration port. `SelfTestDelivery.swift` frame landing budget and order. `SelfTestDisplayHealth.swift` focus scope per display. `SelfTestDisplayIsolation.swift` display isolation and reconnection. `SelfTestDisplayOverrides.swift` lifetime of per-display overrides. `SelfTestDisplayRouting.swift` pointer routing and corners. `SelfTestDisplayTransfer.swift` transfer between displays and the cache. `SelfTestEngine.swift` engine core. `SelfTestFaultsCatalog.swift` catalog fault injection. `SelfTestFaultsEngine.swift` engine fault injection. `SelfTestFloatingClaims.swift` gate of floating window claims. `SelfTestGen.swift` deterministic random numbers and op streams. `SelfTestGrid.swift` grid off and on, arrivals, round trip, shutdown. `SelfTestKeyBindings.swift` `[binds]` resolution and chord text. `SelfTestLatency.swift` verification ladder of the 100 ms budget. `SelfTestLayoutPins.swift` layout override provider and pin rules for tests. `SelfTestLifecycle.swift` lifecycle regressions. `SelfTestModel.swift` model core. `SelfTestNativeFullscreen.swift` native fullscreen classification. `SelfTestNotifications.swift` dispositions of Apple notifications. `SelfTestOpenReassert.swift` re-applying an open. `SelfTestOptionTap.swift` Option tap registry and counting. `SelfTestOverlaySeam.swift` engine gate through the extension. `SelfTestOwnership.swift` held windows stay out of the kernel's placement. `SelfTestOverviewRole.swift` the kernel asks one overview outlet. `SelfTestPanel.swift` side panel open, close, reservation. `SelfTestPersistence.swift` `state.json` version migration. `SelfTestPlatform.swift` platform classification. `SelfTestPluginChords.swift` plugin chord, hold and pointer registries. `SelfTestPluginCommands.swift` command namespace and the half the daemon uses. `SelfTestProperty.swift` model property suite and shrinker. `SelfTestPropertyEngine.swift` engine property suite. `SelfTestRestart.swift` structure kept across a restart. `SelfTestRetry.swift` refused frame retry and give-up. `SelfTestRetrySize.swift` a retried frame keeps its landed size. `SelfTestRobustness.swift` robustness suite dispatcher. `SelfTestSettings.swift` `PluginSettings` cursor. `SelfTestSpace.swift` Space assignment and round trip. `SelfTestSpaceRouting.swift` routing across native Spaces. `SelfTestSpaceTopology.swift` topology restore and unknown shapes. `SelfTestSuspension.swift` suspended display response. `SelfTestSuite.swift` type of a plugin's self-test suite. `SelfTestTrace.swift` trace seam isolation. `SelfTestTransitions.swift` publication with and without the port; operation rules. `TransitionKernelFixture.swift` a kernel for a plugin's transition suite. `DropTargetKernelFixture.swift` the same for a drop suite. `OverviewKernelFixture.swift` the same for an overview suite. `BenchKernel.swift` the bench fixture, public for a plugin's bench. `SelfTestDropTarget.swift` the kernel's drop reports. `SelfTestWallpaperCache.swift` wallpaper cache. `SelfTestPermissionBroker.swift` broker app detection. `SelfTestStacking.swift` stacking restoral rules. `SelfTestSolitaryPins.swift` solitary layout pin rules. `FakePluginHost.swift` `PluginHost` fake for plugin self-tests. |
| `WmSelfTests/Bar/` | `SelfTestBar.swift` bar, slot and popup geometry. `SelfTestBarItem.swift` bar item contract. `SelfTestBarPlugin.swift` bar plugin contract; compiled with the host only. |
| `CLI/` | `main.swift` routes `--config`, `daemon`, `bar`, `check-config` and IPC. `CheckConfig.swift` the file's report, plugins off. `InstalledPlugins.swift` generated: public names, both halves, `InstalledBar`. |
| `plugins/ActiveBorder/` | `Plugin.swift` entry; daemon half; `measure-corners` command. `ActiveBorderController.swift` the tick, the frame and occlusion queries, placement. `ActiveBorderRules.swift` show, poll and occlusion rules; the clip. `ActiveBorderSettings.swift` the two glow keys. `ActiveBorderView.swift` border and glow drawing, cut where covered. `CornerMeasurement.swift` corner measurement for `measure-corners`. `SelfTestActiveBorder.swift` self-test. `BenchRing.swift` the ring benches, in the diagnostics binary only. |
| `plugins/BarClock/` | `Plugin.swift` entry; bar half. `ClockItem.swift` `.center` clock. `CalendarItem.swift` `.body` calendar. `ClockStyle.swift` style constants and calendar metrics. `ClockFormat.swift` clock format, month math, notch and slot width. `SelfTestClock.swift` self-test. |
| `plugins/DropIndicator/` | `Plugin.swift` entry; daemon half; the drop outline and its policy. `SelfTestDropIndicator.swift` self-test. |
| `plugins/InputProfile/` | `Plugin.swift` entry; registers chords and hold. `ProfileChords.swift` the default chord table. `ProfileHold.swift` Eisu hold layer: move, pan, workspace, columns, overview. `SelfTestInputProfile.swift` self-test. |
| `plugins/Launcher/` | `Plugin.swift` entry; daemon half; Option taps. `LauncherArguments.swift` argument split and socket path substitution. `LauncherSettings.swift` six keys per tap count. `SelfTestLauncher.swift` self-test. |
| `plugins/Maximize/` | `Plugin.swift` entry; daemon half; `fullscreen`; maximize pin. `SelfTestMaximize.swift` self-test. |
| `plugins/Overview/` | `Plugin.swift` entry; daemon half; claims the overview; `overview` command. `OverviewCoordinator.swift` open, close, prewarm, panels. `OverviewPlans.swift` card plans, selection. `OverviewPlacement.swift` drag and drop previews. `OverlayPanel.swift` panel, gesture, drawing. `DisplayTicker.swift` display link. `OverviewAppearance.swift` reveal gate and backdrop. `SelfTestOverview.swift` self-test. `BenchOverview.swift` the overview bench, in the diagnostics binary only. |
| `plugins/Transitions/` | `Plugin.swift` entry; daemon half; claims the transition port. `TransitionController.swift` port: glide, slide, cover, prewarm. `TransitionPlan.swift` pan glide plan (pure); columns wait one pixel short. `PageMotion.swift` direction and distance of one publication. `Animator.swift` 1 kHz timer interpolation; glide spring, others bezier. `WorkspaceSlide.swift` per-display cover panel. `WorkspaceSlideProxy.swift` per-monitor cover. `SelfTestTransitions.swift` self-test. |
| `plugins/Wallpaper/` | `Plugin.swift` entry; daemon half. `WallpaperPanel.swift` wallpaper picker at the left edge. `WallpaperSettings.swift` `directory` validation. `SelfTestWallpaperPanel.swift` self-test. |
| `plugins/Zen/` | `Plugin.swift` entry; daemon half; `zen`; zen pin. `SelfTestZen.swift` self-test. `ZenRules.swift` zen area and border; `[plugin.zen]`. |
| `tests/` | `RuntimeLatencyMonitor.swift` frame cluster measurement over CGWindowList. `Bench.swift` development `Bench`; fixtures never write AX. `BenchScan.swift` window list, settle probe and idle tick measurement. `BenchCapture.swift` the capture path over redrawing floating panels. `ring-drag-capture.swift` measures the border's offset and update rate. `DiagnosticsMain.swift` entry of the diagnostics binary that is not installed. `InstalledPluginSuites.swift` generated composition root of the plugin suites. `pan-bleed.swift` poller counting windows that bleed onto the next display. `grid-off-focus.swift` pointer probe; `runtime-grid-off-focus.sh` is the verdict. |

### Layers of the core

`tools/core-layers.tsv` gives every file of `Sources/WmCore/` one row: its primary layer, the layers mixed into it, whether it is a contract, its responsibility, and the unit that will split it. The layers are L0 Platform (AX, spaces, capture, input), L1 Kernel (state and operations), L2 Component (a mechanism without a user of its own), L3 Policy (a decision), L4 Feature (panel, bar host) and L5 Composition (what the daemon starts and with which settings). A contract file is a cross-cutting boundary: every layer may name it and it names no implementation. `python3 tools/layer-matrix.py` runs `tools/xref.py`, counts the references between the layers, and fails on a violation `tools/layer-matrix-baseline.tsv` does not hold, on a count above the baseline, and on one below it (then lower the baseline with `--write-baseline`, which never holds a new or grown violation). A mixed file counts under its primary layer, so the baseline holds today's mixed files as facts, never as an allowlist. The gate needs sourcekit-lsp, so it runs outside the nix build; `--self-test` checks it on a fixture.

## Delivery state in `status`

`status`'s `delivery` comes from the state the engine keeps of frame writes.

| field | content |
|---|---|
| `settling` | true while an animation, a workspace slide proxy or a pan publication (`pan.pending`) is pending |
| `outstanding` | windows whose write is unfinished; each has `id`, `owner` and `stage` (`write` unsent, `verify` waiting on a probe) |
| `unplaced` | windows the engine could not place; each has `id`, `owner` and `reason` (`app-frame` for an app holding its frame, with `requested` and `shown`; `write-failure` for a demotion out of tiling after repeated failure) |
| `gaveUp` | ascending ids of windows whose target write was abandoned; a frame of one of them has not landed |

Poll `status` after a command and treat its frame as landed once `delivery.settling == false`, `delivery.outstanding == []` and `delivery.gaveUp == []`. A non-empty `gaveUp` names a window that will not land, so polling further changes nothing. The deadline is 3 s (`DELIVERY_DEADLINE_MS` in the latency test). `tests/runtime-place-latency.sh` and the other `status` callers read this.

## Apple API

Apple's constants for a window manager each get one disposition. `tools/apple-api-dispositions.tsv` gives every constant `handled` (a product file uses it), `covered` (the same state through another constant) or `excluded` (a rule and a reason); names the system emits that the SDK does not declare go in `tools/apple-api-undeclared.tsv`, and non-public functions in `tools/apple-api-private.tsv`. When the SDK changes, `tools/apple-api.py --update` re-copies the headers into `tools/apple-api-sdk.tsv` and prints the added and removed constants, which then need their own dispositions.

## Design

[Design](design.md) holds where this window manager sits against Apple's window server and its API, the flow from input to frame, window intake and discard, workspace switching and focus intents (each with a TLA+ state chart), the life of a plugin, the nix build and the caveats. The figures are `docs/diagrams/*.svg`, drawn from `.mmd` by `tools/diagrams.py`. The comparison of the channels with AeroSpace, yabai, rift and yashiki is in [the comparison](other-window-managers.md).
