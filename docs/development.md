# Development

This file is for people changing `wm`. It builds two ways, `swift build -Xswiftc -swift-version -Xswiftc 5` and `nix-build`, and the flake's `gates` check runs the static gates below once; each cell's `checkPhase` runs the checks that need the binary it built. The verdict of a revision is `bash tests/verdict.sh`, and `bash tests/gates.sh` is the list before a commit. Users read the [README](../README.md).

## Build and test

### self-test

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./default.nix {}'
```

`wm-diagnostics --bench`, `--bench-scan`, `--bench-probe`, `--bench-tick`, `--bench-status`, `--bench-decoration`, `--bench-frontmost`, `--bench-trace`, `--bench-overview <hold seconds>` and `--bench-capture <windows> <hold seconds>` measure a release build, `--bench-ring-edge` checks the ring's panel and pixels where a window sits at a screen's edge or under a window above it, through a screen capture (so it runs through `tools/launch-trusted.sh`), and `--bench-ring-grow` reads the layers Core Animation holds after the window the ring wraps is resized. `BENCH_ROUNDS=n` repeats `--bench` in one process so `sample` can profile it. `--bench-overview` opens the real overview on the primary display over the 30-window fixture twice, holds and closes each, and prints the milliseconds from each `open()` to its reveal, return and Core Animation commit, and the physical footprint before any prewarm, right after it, `min(1, hold/2)` seconds after the first open and two seconds after the second close, so the prewarm's allocations stay out of the number labelled before the open. `--bench-capture` streams floating panels, which a tiler leaves alone, while they redraw at the frame interval, through the capture path alone, and prints the footprint and frame count through the hold; it needs the screen recording grant, so it runs through `tools/launch-trusted.sh`. `--bench-persist [--archived N]` times the quiet tick's persistence pass on the fixture (the session read, the snapshot walk with N archived Spaces under the first display, the equality the writer holds a snapshot against, the floating and overview placements) and prints the JSON size it would write; `--bench-mouse-move` times the calls one pointer event makes through the tap's `mouseMoved` branch on a fixture whose pointer sits over the focused window; `--bench-micro` times the isolated costs no other bench reaches: the easing table each `config.bezier` read bakes, the bar's two pointer reads, a colour parse and the on-screen window listing; `--bench-window-query` times the window server's per-window frame read (`windowServerInfo`, the read the engine's main thread makes per external move or resize event and per missing window) for a window that is on screen and for one that is gone, with its p90, p99 and maximum, and the on-screen listing the raises make; `--bench-location` times the store's location scans (`location`, `tiledLocation`, `floatingLocation`) over `--windows N` tiled windows and one floating window in each of `--workspaces M` workspaces, for a window of the first workspace, one of the last and one that is in none; `--bench-forget` times forgetting one window (`WindowObserver.forget(window:)`, which filters the element table whole and asks every application's set) with `--elements N` elements held for `--applications M` applications; `--bench-timeout` times the messaging timeout a drain sets on a window's element before its frame write and gives back after, alone and through the writer's lookup, beside the timer's own cost; `--bench-clock` draws the calendar at one second per iteration and steps its month arrows; `--bench-wallpaper-row` times a row's path match, the same match through a symlink and one symlink resolution; `--bench-overview-draw` draws one picture and its two borders into a bitmap context, then the backdrop direct, composed once and copied (`overview-backdrop`); `--bench-slide-content` makes the two `SCShareableContent` calls a workspace slide makes, once per run, one after the other and side by side; the service answers them in a row either way (34 ms both ways over 291 windows), so the slide keeps the plain order. Each takes `--iterations N`, prints medians in microseconds unless the label says milliseconds, and exits non-zero when its fixture did not hold. The hold shows a real `.screenSaver` panel on the primary display; a 20 ms timer keeps the panels ignoring mouse events so a click reaches the window under them, but the panel still calls `makeKey`, and this mode does not measure the key window. The bench modes keep trace and state in a temporary directory of their own, so they trace only under `WM_TRACE`. The installed binary links neither the suites nor the bench. The output is one line, `model tests passed`; AX and ScreenCaptureKit behaviour is checked by hand. Bar suites (`Sources/WmSelfTests/Bar/`) are called through `barSuites()` of the generated `OptionalSuites.swift`, empty without a plugin. In a checkout, `swift build && "$(swift build --show-bin-path)/wm-diagnostics" --self-test` runs the same suites and the plugins'.

Check the pi extension's report shape in the plugin of your own repository, at `integrations/pi-agent-state.ts`. `--config PATH` is read only as the leading pair of arguments, once; later it is refused.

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
python3 tools/plugin-list.py --check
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

`plugins = []` builds the core alone, without the status-bar host or the side panel; `plugins = [ "Tabs" ]` builds one external plugin; and both in one list build too. `verify.nix` holds the verification matrix as derivations: `minimal`, `default`, `fixture` (`plugins = [ "Fixture" ]` from `tests/fixture-plugin`), `personal` (the built-ins plus `pluginSources` and `settings`) and `matrix`, the probe over the first three. Each is a profile (`wm-profile.nix`): `mkProfile` takes `plugins`, `pluginSources`, `settings` and `barHost`, and returns `package` (what a deployment installs), `bare` (the compiled build, one derivation for every `settings`), `config` (the store file `settings` render to) and `checks`; `checks.deployment` is `package` itself. `lib.nix` exposes `mkProfile`, and `default.nix` returns `profile.package`. A deployment requires `checks.matrix` and `checks.deployment` in its build (home-manager: `home.checks`): a red cell blocks the switch, and nix reuses a cell's output while the pin stands. The Home Manager module sends `prepare-restart` at a switch; by hand, send it first: the next daemon restores the parked windows.

`tools/concurrency-warnings.py --out DIR` splits `-strict-concurrency=complete` SIL diagnostics per line, file and summary (`-typecheck` skips the isolation checks). `@MainActor` is not yet complete.

`python3 tools/machine-census.py DISASSEMBLY` reads `xcrun otool -tvV` output through `xcrun swift-demangle` and gives one row per function: its instruction count, its transfers by class (ARC, exclusivity, allocation, witness table, bridging, Objective-C and CoreFoundation, CoreGraphics geometry, the AppKit and SkyLight entry points, own, other system, unnamed, indirect and tail) and its twelve most-called targets. `calls` counts `bl` and `blr`, while `tail_b` counts the `b` that leaves the function. `--summary` gives the whole-binary totals, `--functions REGEX` selects by demangled name, `--top` with `--sort` ranks, `--tsv` writes the rows, `--own` overrides the modules that count as own (by default `WmCore`, `wmPlugin` and every directory under `plugins/`), and `--self-test` checks every class and one row's arithmetic on a fixture.

## Gates

The flake's `gates` check runs the repository-wide gates and probes once per revision; each cell's `checkPhase` runs the checks that need the binary it built:

- `python3 embed-svg.py --check` compares each plugin's `Assets/*.svg` with the committed `EmbeddedBarAssets.swift`, under `plugins/<Name>`, else `external/<Name>`. `--write` writes only under `plugins/`.
- `python3 tools/layer-gate.py` turns each module's SIL and written type names into directory references and fails when one points up the order `Model, Support, Spaces, Windows|Persistence, Contract, Engine, UI, Daemon|WmDarwin|WmRuntime|WmWidgets|WmBarHost|WmSelfTests, Plugins, CLI` outside the pairs of `tools/layer-baseline.tsv`. `Plugins` is the reserved rank of plugin directories, where naming another fails as `plugin A uses plugin B`. Delete a baseline line once its pair is gone. It also refuses a copy that names `Engine` or `Launcher.Feature` from `Model/`, or `Launcher.Feature` from `Wallpaper/`, and a test file that builds `Engine` without `ports:`.
- `python3 tools/readme-tables.py --check` checks that the table of [files.md](files.md#directory-files-and-roles) lists every file of `Sources/`, `plugins/` and `tests/` once, that README's configuration table matches the keys of `Config.swift` and of the `PluginSettings` accessors under `plugins/`, that every link resolves, and that README is at most 32768 bytes, this file 65536 and `files.md` 32768: the three are in the package's source. A path a revision is named before (`d68fc88:Sources/…`) is that revision's. No document but the migration one names on the host a member the host refuses (`dispatchFrame`, `raise`, `parkFrame(for:)`, `detachOwnedWindow`, `add(pointer:)`): the sheet says what was removed, the others say what is. `--write --config DIR` rewrites the key table (DIR from `tools/config-usage.py --out`). `--self-test` runs the same rules on fixtures.
- `python3 tools/readme-examples.py --check` holds README's "Four ways to take it": each of its four blocks is a copy of a tracked source that a check of the flake builds (`home-manager/example.nix`, the names `flake.nix` assigns under `packages`, the `configured` home of `home-manager/check.nix`, the arguments of the fixture cell of `wm-profile.nix`). A block that drifts from its source fails, the block named; `--self-test` runs on fixture sources.
- `python3 tools/breaking-changes.py --check` holds [migration.md](migration.md): every pointer of its sheet, `docs/breaking-changes.tsv`, names a revision that is an ancestor of HEAD, a path in that revision's tree and a line within the file; and the document's tables are the sheet as rendered (`--write` puts them there). The prose around the markers is written by hand. `--self-test` runs on fixtures.
- `python3 tools/target-gate.py --check` fails when `tools/targets.tsv` disagrees with the library targets `Package.swift` declares under `Sources/`, or when a directory there holds a Swift file on no row's path. The `wm-diagnostics` target's files are the manifest's too: a Swift file under `tests/` that `Package.swift` compiles and the `swiftc` call `wm-build.nix` makes for `WmDiagnostics` does not name fails the gate, as does a name the manifest's `exclude` leaves out. The nix build compiles the in-tree modules from that table, one row each (`name`, `path`, `depends`, `flags`, `when`), in file order. The flags are `-` (none), `public` (a copy of its module lands in `modules/public`, the only directory a plugin's search path names; each row's module lands in `modules/row/<name>`, and a row compiles against its `depends` alone), `kit` (linked into `wm-diagnostics` alone) and `optional` (linked only by the plugins whose files import it). No module is compiled for testing: a row flagged `testing` and an in-tree target with `-enable-testing` are refused. Every in-tree module compiles once, under the package name (`-package-name wm`; SwiftPM passes its own), so a declaration marked `package` is visible to these modules alone and a plugin, compiled without the name, meets it as `inaccessible due to 'package' protection level`.
- `python3 tools/machine-gate.py --check` fails when a file behind a port names a machine symbol that port answers. `tools/ports.tsv` gives each requirement of `PlatformPort`, `WindowWriter`, `PicturePort` and `WindowWatch` the symbols it stands for; the files of `BEHIND` (`Sources/WmKernel/Engine/`, the window catalog) name none of them, save a file that waits in `WAITING` for the slice that moves its reads behind the ports it names; the gate reports the wait when it is over and what the file still reads behind another port. A stale row, a requirement without a row, an empty scope and a wait outside every scope fail too.
- `python3 tools/nix-settings.py --check` fails when `wm-settings.nix` differs from a fresh generation out of the key table of `Config.swift` and the `plugins/` accessors. Run it with `--write` when adding a key or a plugin, or changing a default or a range.
- `python3 tools/apple-api.py --check` gives every SDK constant one disposition: a `handled` row's evidence file uses that constant, a `covered` row names a `handled` constant, and product files spell no SDK value as a string. `--update` re-copies the constants when the SDK changes.
- `python3 tools/plugin-api.py --check` regenerates `tools/plugin-api.tsv` by text scan and compares it (`--write`), and fails when a `Sources/WmCore/` file other than `Windows/AXKernel.swift` names an AX element type; `--self-test` checks the scan, the comparison and that rule on a fixture tree. An audience is a module's: `plugin` for `WmCore` and the rows flagged `public`, `suite` for the row flagged `kit`, `package` for any other row.
- the frame boundary, in the `gates` check: the host has no `applyFrame`, `dispatchFrame`, `raise`, `parkFrame(for:)` or `detachOwnedWindow`, and `OwnedWindow` has no public initializer, each proven by a probe typechecked on a plugin's search path under its refusal message. A plugin writes a frame through the `OwnedWindow` its `claimFloatingWindow` answered alone, and the kernel refuses that claim to the plugin that holds the transition extension, so every frame and raise of a transition goes through its `TransitionOperation`. `ownedWindowRules` in the self-test holds the runtime half.
- `python3 tools/boot-list.py --check` lists what the daemon's boot names outside its floor (the engine, the IPC server, input, the plugins) and fails on a use without a row in `tools/boot-list.tsv`, a stale row or an `UNREVIEWED` one; `--write` adds rows as `UNREVIEWED`.
- `python3 tools/wait-list.py --check` counts the lines where test code waits on the clock (`Thread.sleep`, `usleep`, `asyncAfter`, `run(until:)`, a `Date()` deadline), a file a row of `tools/waits.tsv`, and fails when a file waits more often than its row, has no row, or its row is stale or unwritten: the counts only fall, and each fall is `--write` and a reviewed diff. 93 lines in 24 files today.
- `python3 tools/layout.py --self-test` checks the unit mapping the other gates share.

The `gates` check then probes the gates: a constant with no disposition, a `Model/` file naming `Engine` or `Launcher`, plugin `Wallpaper` naming plugin `Launcher`, a machine read in `WmKernel/Engine/`, boundary probes against the search path of a plugin and the frame boundary (the names are `wm-build.nix`'s), one against the path of each in-tree row and of the CLI, the compile of `tests/fixture-plugin/` against it, the DEBUG compiles of the in-tree modules, the compile of `tests/RuntimeLatencyMonitor.swift` and its self-test, and the `--self-test` of `apple-api.py` and `plugin-api.py`. Each cell's `checkPhase` runs the symbol checks (`wm` links no `WmSelfTests`; a plugin-free `wm` refuses `bar` and links neither the status-bar host nor the edge strip), `wm check-config` on an unclaimed section, no file, an empty file and a claimed key, and `wm-diagnostics --self-test`.

## The verdict of a revision

`bash tests/verdict.sh` judges the checkout's revision as this repository judges it, from the checkout and its lock alone, on Darwin. The checkout must be clean. Every step runs on a detached worktree of HEAD, so nothing a step writes lands in the working tree (`nix-input-check.py` writes junk and a marker; `xref.py` builds an index), and nixpkgs is the lock's. Each step prints its class and its last line; the last line is the verdict. A step skipped for want of a tool this machine lacks makes it `INCOMPLETE`, never `PASS`: exit 0 is every step passed, 1 is a failure, 2 is a skip or a refusal.

| Step | Class | What it holds |
|---|---|---|
| `tests/gates.sh` | structure | the twenty-one gates above that need no build |
| `tools/nix-input-check.py` | schema | the source input and the product derivation are one on the checkout, after Python ran, and on a Git pin of HEAD; one changed Swift file gives another derivation, and a script or a Nix file added under `tests/` the same: under `tests/` the build reads Swift files and the fixture plugin alone, and under `tools/` the tools of the build and what they read (`toolsOfTheBuild` in `wm-build.nix`) |
| `tools/nix-profile-check.py` | schema | the 40 rules and the 28 refusals of the Nix entries |
| `tools/config-render-check.py` | schema | the renderer's fixture is the committed literal, and each refusal names its key path |
| `tools/xref.py`, then `tools/layer-matrix.py` | structure | the cross-reference once per revision with `Sources/WmSelfTests` kept closed (`--skip`: 26 of the kit's 76 files crash SourceKit on a reference query; what the kit names still counts through the index store, the kit's own symbols are not asked, and no layered file writes into the kit), cached under `~/.cache/wm/verdict/xref/` by the trees it reads (`Sources`, `plugins`, `tests`, `Package.swift`), by its two tools and by the closed directory, then the layer matrix over it; skipped without `sourcekit-lsp` |
| each check `flake.nix` declares | structure, compile, runtime, schema, model | built in one `nix build` from the lock's nixpkgs with no `NIX_PATH`, so no channel's `<nixpkgs>` is reached: `gates` (the repository-wide gates, boundary probes, DEBUG compiles, fixture suite and `RuntimeLatencyMonitor` self-test, once per revision), `matrix` (the three cells and `tests/nix-minimal-core.sh`), `deployment`, `homeManager`, `activation`, `cells` (the daemon-only and the host-idle selection: no status-bar host by the binary's symbols; `wm bar` exits at once with the one line), `contract` (three builds against `tools/contract-baseline.txt`), `asset` (a path value names its store copy, and the copy is in the closure), `spec` (the ten configurations of the five TLA+ models in `spec/`, on any system); a check the script names no class for fails the verdict |
| `nix flake check` | flake | every check, and the packages and apps |

What the verdict does not hold, and who does: the Personal selection and its contract (the consumer's, from its private plugins); a real login (the TCC grant, launchd's timing, the runtime tests below); the feel on a machine (the benches). None of these is read from a green verdict.

## Local gates

These need more than the tree, and `checkPhase` does not run them. Where each runs is its first words.

- `python3 tools/config-render-check.py` compares the render of `settings` in `tests/nix-config-fixture.nix` with the literal in `SelfTestConfigRender.swift`, and checks that each `refused` entry fails with its key path. `--write` rewrites the literal. Needs `nix-instantiate`. The self-test `configRender` parses that literal and holds the typed values, so a float, an escape or a slot order that the renderer loses fails every build.
- The verdict's `contract` runs `python3 tools/contract-snapshot.py --compare tools/contract-baseline.txt bare=… default=… fixture=…`: the usage, each command's exit status and the `check-config` answers of three builds against the committed snapshot. A build that changes an answer updates the snapshot in the same commit. `--self-test` runs in `checkPhase`.
- `python3 tools/nix-input-check.py` evaluates the source input and the product derivation three times, on the checkout, on the checkout after Python ran and on a Git pin of HEAD; the three must be one, and one changed Swift file must give another derivation. A script and a Nix file added under `tests/` must give the same derivation. It needs `git`, `nix-instantiate` and a clean tree, so the verdict runs it, on its detached worktree. `--self-test` runs in `checkPhase`.
- `python3 tools/nix-profile-check.py` evaluates `wm-profile.nix`, `default.nix`, `lib.nix` and `verify.nix` with no build: the package is the deployment check for every argument, settings never rebuild the Swift build, a selection keeps its order, the matrix is one derivation whatever the profile says, the entries return one package, a path value goes into the store with its reference kept while a string is copied nowhere, a float keeps its digits, and each bad argument stops the evaluation with a message that names it. It needs `nix-instantiate`, so the verdict runs it. `--self-test` runs in `checkPhase`.
- `tests/gates.sh` runs `python3 tools/window-managers.py --check`, which builds the tables and five diagrams of `docs/other-window-managers.md` from three TSVs (`--write`) and reads this repository's `path:line` in the tree: no comment line, and it names a term of its row. `--verify-source <project>=<dir>` reads another project's at its commit.
- A local gate with a renderer of its own: `python3 tools/diagrams.py --check --pele PATH` checks each `docs/diagrams/*.mmd` against its committed SVG, and that no SVG lacks a source or a `docs/*.md` that shows it. `--write` redraws (pele is `tools/pele.nix`).
- A real session: `bash tests/bench-isolation.sh` runs each bench mode under a fake home that carries the trace marker, requires `--bench-overview` to hold an open panel and to have decoded a picture at prewarm, and fails when the content hash of the daemon's directory under that home changes. It builds a release `wm-diagnostics` unless given the binary.
- The verdict's `matrix` runs `bash tests/nix-minimal-core.sh`, which checks the minimal-core matrix over three builds (`plugins = []`, the default, and `plugins = [ "Fixture" ]` from `tests/fixture-plugin`; three output paths skip the builds, as `verify.nix` runs it as `matrix`). The ten features moved out of the core (active border, bar, drop indicator, overview, panel, transitions, input profile, `measure-corners`, maximize, zen) must have no symbol in the plugin-free binary and one in the default; `fullscreen`, `zen`, `measure-corners` and `overview` must be absent from the plugin-free `usage` and appear once in the default's; `fixture:ping` must appear only in the external build; no build may link the self-test module. It prints the three binary sizes.

## Writing a plugin

A plugin is one directory and the Swift modules it makes (the directory name is the module name). Where a file sits says what it is:

| Place | What builds there |
|---|---|
| the root | the product, the module `<Name>`: the files `wm` links |
| `Tests/` | the suite, the module `<Name>Tests`: self-tests and benches, linked into `wm-diagnostics` alone; optional |
| `Assets/` | images; `python3 embed-svg.py --write` embeds them into `EmbeddedBarAssets.swift` at the root |
| `integrations/` | files the package installs at `share/wm/<Name>/integrations/` |

`plugin.json` names the entry type of each half:

```json
{"entry": {"daemon": "Feature", "bar": null}}
```

A half the plugin does not have is `null`; the other is the type name in the product that conforms to it (`Feature` in every plugin here). `tools/plugin_manifest.py` is the one reader of the manifest and of the four places (`--product`, `--suite`, `--lists DIR OUT`); `Package.swift`, the nix build and `tools/plugin-list.py` take their file lists from it, so a file moves from the product to the suite only by moving. The bar is core, in `Sources/WmCore/Bar/`, present only in a build with at least one plugin; it is not a plugin. The generated composition root names each half's type in a typed position, so a type that lacks a half the manifest claims does not compile. State belongs to `Feature` and engine operations go through `PluginContext.host` (`PluginHost`), a handle the daemon hands a plugin in `init(context:)` and `reload(context:)`. The smallest example is `tests/fixture-plugin/`.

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

### From the layout before the manifest

A plugin written before `plugin.json` kept its suite beside its product. The smallest move:

| Before | After |
|---|---|
| `SelfTest<Name>.swift` and `Bench<Name>.swift` beside `Plugin.swift`, told apart by a `PluginSelfTests` mention | `Tests/SelfTest<Name>.swift` and `Tests/Bench<Name>.swift`, each starting with `@testable import <Name>` |
| the halves read from the `Feature` declaration | `plugin.json`, for example `{"entry": {"daemon": "Feature", "bar": null}}` |
| `Assets/` and `integrations/` | the same |

A directory without `plugin.json` is refused with the file and this section's name.

### What the compiler refuses

Plugin modules compile against `modules/public` alone (`WmCore` and `WmWidgets`); a suite adds the in-tree rows' directories (`WmSelfTests`, `WmKernel`, `WmDarwin`, `WmRuntime`, `WmBarHost`) and `modules/plugins/`, where the other plugins' modules land. Each in-tree row compiles against its row's `depends` alone and the CLI's path has no kit: a file that imports a module above its own fails with `no such module` in the nix build as under SwiftPM. So the kernel does not exist after `import WmCore` (`cannot find type 'Engine' in scope`), and a plugin can import neither the kernel (`no such module 'WmKernel'`), the machine's answers (`no such module 'WmDarwin'`), the runtime (`no such module 'WmRuntime'`), another plugin (`no such module 'Launcher'`) nor the kit (`no such module 'WmSelfTests'`). `checkPhase` checks all six, every pair of built rows and the CLI's path, that a suite's path refuses `@testable import` of those four (no in-tree module is compiled for testing), that each in-tree module with a `DEBUG` block compiles once more with `DEBUG` defined, in table order (no cell is built in debug; the kit's debug-only audit checks name declarations the kernel declares under `DEBUG` alone), and that `tests/fixture-plugin/` compiles against the path of a product and its suite against the path of a suite.

`tools/plugin-list.py --check` closes what only text can, on every Swift file of both roots:

- no `plugin.json`, an unknown key, a half that is not a type name or no half at all is refused with the file. The compiler holds the declaration to the manifest.

A framework a plugin imports is linked through its import in both builds (measured: an external plugin that imports `CoreImage` builds with no framework flag); the nix profile takes no framework list.
- no `@testable` and no `@_spi`, except `@testable import <Name>` on the first line of a file under `Tests/`, which reaches the plugin's own internals and nothing else. The same lint refuses both in every file under `Sources/` and `tests/`: the kit, the CLI and the tests import an in-tree module plainly, and a declaration only they need is `package`. The compiler refuses `@testable import WmCore` in a plugin and `@testable import WmKernel` in a suite (`was not compiled for testing`); `checkPhase` proves both on the search paths `buildPhase` wrote down.
- no declaration of `audience` `cli` (`App` and its members), the CLI entry the compiler would otherwise show a plugin.

The model a plugin reads is the kernel's to change. `host.records` and `host.workspaces(for:)` hand out the kernel's own objects, and every stored property of `WindowRecord` and `Workspace` is `internal(set)`. A plugin reads them and writes through the host's operations (`claimFloatingWindow`, which answers an `OwnedWindow` whose `applyFrame`, `parkFrame` and `detach` are the plugin's only frame writes, `releaseFloatingWindow`, `setOverlayRetreat`, the layout pin operations). `checkPhase` typechecks each write form a second module has on the search path of a plugin and requires its refusal, among them `cannot assign to property: 'overlayRetreat' setter is inaccessible`, `cannot pass immutable value as inout argument: 'state' setter is inaccessible` and `value of type 'any PluginHost' has no member 'applyFrame'`. A suite builds the state it reads with `fixtureWorkspace(id:state:)` from `WmSelfTests`.

A plugin sees the rows of `tools/plugin-api.tsv` whose `audience` is `plugin`: one row per public declaration and member of the two modules, so the diff between two versions is the migration cost. A suite may also name the rows whose audience is `suite`: the kit's. In a build tree, `plugin-list.py --check` resolves each name under `plugins/<Name>` and `external/<Name>`, and a plugin left out is linked nowhere, so its commands appear in neither `usage` nor dispatch.

### The order the daemon calls

- `CommandRegistry` (`Sources/WmRuntime/CommandRegistry.swift`) is built once from the installed plugin table at every entry (the CLI, `check-config`, the daemon). `CoreCommand` spells each core command once: its name, how many words it takes and its usage line. The daemon's `perform` switches on it, so a command without a handler does not compile. `Ipc.parseArguments` and the two name lists of `Ipc` are gone; a plugin's self-test parses through `commandParser(accepting:)` of the test kit.
- `init(context:)` in `DaemonDelegate.init`; `context` holds `config`, `host` and `settings`, and chords are registered here.
- `start()` in list order from `applicationDidFinishLaunching`, `prewarm()` 0.1 s after launch, `stop()` in reverse in `stopServices` and then `resign()` on its host, `reload(context:)` on every `reload-config`.

`Engine.reload(_:plugins:)` is that reload: every plugin reads the new file first, then the kernel reloads itself, so the `settingsChanged()` it asks a region's owner meets settings the owner has already read. It answers each plugin's cursor, in plugin order.

A plugin reads its section through `PluginSettings`. `bool`, `int`, `double`, `string` and `stringArray` take the key and a default; the two numbers also take a closed range (`in:`). A value that does not parse, or lies outside the range, keeps the default and is reported at the key's line. `tables(under:)` answers the tables of that name in file order, the section's own `[plugin.<name>.<table>]` and each entry `[plugin.<name>.<table>.<entry>]`, whether or not the file names the first above the others; a table the plugin never asks for is reported as not read. `fail(_:_)` and `reject(_:)` note what the plugin finds wrong itself, at a key's line or at the header. `report` is those notes with everything the plugin did not read.

`Config.sectionAliases` is the older spelling of a plugin's section: `[panel]` for `[plugin.panel]`, and `[panel.<table>]` for its tables. The alias counts only while the plugin is linked; without it `[panel]` is a section no installed plugin claims. `ConfigLoad.settings(for:)` hands a file written that way to the plugin under its own name, and a report spells the section as the file did. A part the file names both ways is one issue, at the alias's line, and the own name is read. `wm-settings.nix` keeps `core.panel`: the generator copies the plugin's options under the alias, and the renderer writes them as `[panel]`. The module also names its table lists (`tables`) and, per alias, its own name and list names (`sectionAliases`). A table list with no entry renders no line: a key `app = []` would be one the plugin reports as not read. `tools/config-render-check.py` pins such renderings in the `rendered` entries of `tests/nix-config-fixture.nix`.

A command is declared in `static let commands: [PluginCommandSpec]` with `Feature.make("usage", on: Feature.self) { feature, args in ... }`. It takes any words and judges them itself, unless it is declared with `PluginCommandSpec(usage:arguments:run:)`: `.noWords` refuses a word and `.oneWord(missing:)` takes at most one and reads `missing` when there is none, the rules the core's commands follow, so the CLI refuses a line that breaks one with exit 2 before the daemon is asked. The daemon keeps the rule itself: a request that breaks it is refused before the command runs, from a bind, a chord or a socket client alike, and one that leaves the word out carries `missing`. The `panel` command takes at most one word. Its name, the first word of `usage`, is `<plugin>:<verb>`: `<plugin>` is the public name (`Wallpaper` becomes `wallpaper`), `<verb>` a non-empty run of lowercase letters, digits and `-`. Core command names have no `:`, and a plugin cannot use one. `DaemonDelegate.init` builds the `CommandRegistry` from the installed table, then calls each `init(context:)` under `engine.serving(<plugin>)`. A name that breaks a rule, and a second declaration, gets one stderr line (plugin, usage, rule); the plugin runs without that command.

Chords work the same way: `context.host.add(chord: PluginChordSpec(keyCode:modifiers:request:isEnabled:))` in `init(context:)`, where `keyCode` is a Carbon `kVK_…` and `modifiers` a `ChordModifiers` (`command`, `alternate`, `control`, `shift`, matched exactly against the event flags). A chord on the Eisu key (key code 102, the hold key), or one with an earlier owner, is refused with one stderr line (owner, chord, rule; both owners and commands when taken). `add(chord:)` outside construction is refused. Lookup runs through `[binds]` first and plugin chords second, and `[binds]` may name an installed plugin's command, with or without a chord. The core's default chord table is empty; the chords shipped here are the `input-profile` plugin's table.

Holds and Option taps use one registry each. `add(hold: PluginHoldSpec(keyCode:window:request:))` holds one modal key: pressed without modifiers, `request(keyCode)` answers each keyDown, and releasing it unused within `window` seconds replays the tap. `add(optionTap: PluginTapSpec(count:request:isEnabled:))` counts double and triple Option taps and sends that plugin's `request` per `count`; only 2 and 3 are allowed, `isEnabled` runs on every hand-over, and false sends nothing (`Launcher` takes `launcher:double-tap` and `launcher:triple-tap`). Each registry has one owner; a second, or an `add` outside construction, is refused with one stderr line. A key with no spec reaches the app unchanged, and `[binds]` still applies.

The extension points (`LayoutExtension`, `InputExtension`, `TransitionExtension`), the overview and the reserved region have one owner: `claim(layoutExtension:)`, `claim(inputExtension:)` and `claim(transitionExtension:)` return `Bool`; `claim(overview:)` and `claim(region:)` answer the source the owner reads through. The `panel` plugin (`plugins/Panel`) holds the region and answers the `panel` command: a build without it has no side panel and no `panel` command. Its settings are its own (`PanelSettings` reads `[plugin.panel]`); `Config` holds none of the panel's keys. A claim is made in `init(context:)`, like a chord or a tap; outside construction, and as a second claimant, it is refused with one stderr line that names the type.

Every registration ends when the daemon stops the plugin. After `stop()` the daemon calls `resign()` on the plugin's host, which revokes its live transitions, lets go of its claims, and ends its chords, taps, hold, layout override with the override's pins, drop observation, decoration port and floating claims. From then on that host answers false to every registration, the kernel asks the plugin nothing, the source `claim(overview:)` answered refuses its asks, and the region the plugin held is vacant again. The plugin's own `stop()` does not end a registration: a claim outlives `stop()` and `start()`, and only the plugin's own release or the daemon's `resign()` clears it.

A floating window is a claim per owner: `claimFloatingWindow(_:)` and `releaseFloatingWindow(_:)` set and drop this plugin's claim. A claim can be made at any time; it ends with the plugin.

`observeDropTargets(_:)` answers a `DropObservation`. A plugin has one: a second call ends the first body, so a `start()` that runs twice does not double the reports; `end()` on the observation stops them, and `resign()` ends the one still held.

### Showing a plugin in the bar

When `Feature` also conforms to `BarPlugin`, the `bar` process builds it too. Its `BarContext` holds only `settings` (the bar has neither engine nor `host`).

- `init(context:)` in `BarMain.run`, after `Config.load`, in composition-root order; `context.settings` is the `[plugin.<name>]` cursor, with the plugin's tables under it (`tables(under:)`, in file order).
- `makeItem(for:)` once per slot: `.center` and `.leading` per display; `.body`, `.heading` and `.section` per popup opening.
- `start()` after the panel is built, in order, and `stop()` in reverse.

An item is an `NSView` with `extent` (a width, except `.section`, where it is a height), `onExtentChanged`, `popupTitle`, `press(_:at:)`, `shown()` and `hidden()`. `popupTitle` is the icon and label of the title strip (`PopupTitle`), nil by default; the title is the first one among `.body` items, else among `.heading` and `.section` items (`PopupView.title`). An item of `extent` 0 is not placed, and `onExtentChanged?()` lays its surface out again. A display rebuild and a popup reopening call `makeItem(for:)` again, then `hidden()` on the old item. `press(_:at:)` gets a point in the item's own coordinates; the strip delivers both clicks, the popup only the left one. `.center` sits at the strip's centre, only the first plugin's item is placed, and its `extent` is twice the label's hit width; a press on its frame toggles the popup. `.body` is the popup's left column; the popup is 44 pt of title strip plus that `extent`, or, with no `.body`, the stacked `.section` heights (`BarGeometry.popupHeight`). A `.section` that does not fit is dropped, and a popup with neither `.body` nor `.section` has no column and does not open. The `.leading` column's right edge is 8 pt inside the centre slot's left edge (or the notch's). The bar has no built-in item: the five slots fill in plugin order from plugin items alone.

Commands run in the daemon, so a `BarPlugin`-only plugin cannot have them. Without the host (`plugins = []` or `barHost = false`) `bar` exits 2 as an unknown command. The default order puts `BarClock`'s clock and calendar body there.

### A bar plugin outside this repository

`pluginSources.<Name>` takes a bar plugin from outside the repository. The directory holds what `plugins/<Name>/` does: `plugin.json` with `"bar": "Feature"`, `public final class Feature: BarPlugin` in `Plugin.swift`, its `BarItem`s (which slot each takes is `makeItem(for:)`'s choice) and a generated `EmbeddedBarAssets.swift`. `python3 embed-svg.py --write` writes only under `plugins/`, so an outside plugin commits its own; `--check` reads `external/<Name>` when `plugins/<Name>` is not a directory, and a plugin dropped from `plugins/` drops its line from `TARGETS`. The install rule of [Use with nix](../README.md#use-with-nix) copies `external/<Name>/integrations/` to `share/wm/<Name>/integrations/`.

### self-tests for a plugin

A plugin's self-test is a free function (`func name(_ test: inout SelfTest)`) in a file under `Tests/`, listed in `extension Feature: PluginSelfTests { static let selfTests: [SelfTestSuite] }` on the daemon entry type (the bar entry type of a bar-only plugin). `wm-diagnostics --self-test` runs them after the core suites (`SelfTest.run(pluginSuites:)`). The suite is the module `<Name>Tests` in both builds and never enters the product: `Package.swift` gives `WmCLI` the product targets alone and `wm-diagnostics` the suites, and the nix build links the same way, then refuses a binary that links a suite outside `wm-diagnostics`. Put a suite on the side that owns the policy: the shipped chords and the Eisu hold keys are in `plugins/InputProfile/Tests/SelfTestInputProfile.swift`, while the core `SelfTestKeyBindings.swift` and `SelfTestEngine.swift` hold only `[binds]` resolution and the pass-through when no spec exists. An `extension SelfTest` in a plugin directory belongs to `WmSelfTests`, so naming a plugin type there fails the layer gate as `WmSelfTests uses <Name>`.

### Adding a plugin to this repository

1. Make `plugins/<Name>/` with `plugin.json` (the halves `Feature` conforms to) and `public final class Feature: WmPlugin` in `Plugin.swift` (plus `BarPlugin` for a bar item, both for both). A suite goes under `Tests/`.
2. Run `swift package purge-cache`: SwiftPM's manifest cache is keyed on `Package.swift` and does not see a new directory (a nix build re-evaluates, so it needs nothing).
3. Regenerate and commit `Sources/CLI/InstalledPlugins.swift` with `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift` (no selection, so every directory under `plugins/`).
4. Check with `python3 tools/layer-gate.py` (the `Plugins` rank: no plugin uses another), `python3 tools/plugin-list.py --check` and `swift build`.
5. Build the matrix: `nix-build -E 'with import <nixpkgs> {}; callPackage ./verify.nix {}' -A matrix`, and with `pluginSources.<Name> = ./path` and `settings` for `-A personal`, which is the package a deployment with these arguments installs.

## Layout

`Sources/WmCore/` and `Sources/WmKernel/` are one folder per feature each, and `Sources/WmDarwin/` and `Sources/WmRuntime/` hold their files directly, with no feature folder. Self-tests are in `Sources/WmSelfTests/`, the CLI in `Sources/CLI/`, and a plugin is a folder under `plugins/` that nix's `plugins` argument selects at build time (an outside plugin is copied to `external/<Name>/`). The modules are `WmCore`, the SDK: the contracts, the values a plugin reads and the AX reads it may make itself; `WmKernel`, the engine and the stores, which names the SDK's in-tree declarations (`package`) and which no plugin imports; `WmDarwin`, the machine's answers: the AX reads and writes, the Space queries, the window observer and the captures, above the kernel and its ports, which no plugin imports; `WmRuntime`, the daemon's own: the composition root, the IPC socket, the command table, the key bindings and the event tap, above the kernel and named by no plugin; `WmBarHost`, the optional status-bar process host (`when = bar`), which depends on `WmCore` alone and which no plugin imports; `WmWidgets`, the widgets plugins share (`SidePanelButton.swift`, `BorderDrawing.swift`), which a plugin names in `import WmWidgets` and the nix build links only when a selected plugin does; `WmSelfTests`; and, per plugin, its product and its suite. `Package.swift` scans `plugins/` for its plugin targets, the nix build compiles the in-tree modules from `tools/targets.tsv` and only the selected plugins into one binary, and `tools/target-gate.py` holds the table to the manifest. The internals `WmSelfTests` needs are marked `package`: no in-tree module is compiled for testing. `CLI/` depends on `WmCore`, `WmKernel`, `WmDarwin`, `WmRuntime`, `WmBarHost` and the product target of each plugin, and only `wm-diagnostics` links the test kit and the suites.

The table of every directory, its Swift files and each file's role is [files.md](files.md#directory-files-and-roles).

### Layers of the core

`tools/core-layers.tsv` gives every file of the six layered modules one row: its primary layer, the layers mixed into it, whether it is a contract, its responsibility, and the unit that will split it. The layers are L0 Platform (AX, spaces, capture, input), L1 Kernel (state and operations), L2 Component (a mechanism without a user of its own), L3 Policy (a decision), L4 Feature (panel, bar host) and L5 Composition (what the daemon starts and with which settings). A contract file is a cross-cutting boundary: every layer may name it and it names no implementation. `python3 tools/layer-matrix.py` runs `tools/xref.py`, counts the references between the layers, and fails on a violation `tools/layer-matrix-baseline.tsv` does not hold, on a count above the baseline, and on one below it (then lower the baseline with `--write-baseline`, which never holds a new or grown violation). A mixed file counts under its primary layer, so the baseline holds today's mixed files as facts, never as an allowlist. The gate needs sourcekit-lsp, so it runs outside the nix build; `--self-test` checks it on a fixture.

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
