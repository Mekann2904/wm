# Migrating from `d68fc88`

For a consumer that pins wm at `d68fc885` and moves to this revision. Three things break: a plugin that compiled then, a configuration key that was read then, and the Nix that installs the package. The daemon's state does not: version 10 of `state.json` is what both read, and the decoders of the versions before stay (below).

The sheet is `breaking-changes.tsv` beside this document. `python3 tools/breaking-changes.py --check` holds every pointer of the sheet, and the tables below.

## What breaks

<!-- breaking-changes: begin -->

Since `d68fc88`, by area. *Since* names the commits that made the change; *evidence* the lines it was read at (`revision:path:line`, a path alone is at HEAD).

### The configuration file

| Before | Since | Now | Evidence |
|---|---|---|---|
| [capture] idle-frame-interval-ms + Config.captureIdleFrameIntervalMs + Nix core.capture.idle-frame-interval-ms | 9c8b924 | removed; a file naming idle-frame-interval-ms gets unknown key ... in [capture]; no Nix option | d68fc88:Sources/WmCore/Support/Config.swift:57,212,453-455; d68fc88:wm-settings.nix:60; d68fc88:README.md:118; 5403fd7:Sources/WmSelfTests/SelfTestConfigIssues.swift:176-180 |
| [panel] and [panel.app.<n>] core sections always read; Config.panel / PanelConfig / PanelAppConfig | f49ff5e, 54ef95f | canonical [plugin.panel] + [plugin.panel.app.<n>]; [panel]/[panel.app.<n>] are aliases only while Panel plugin is linked, else unclaimed section; a partial selection using panel settings or command must add Panel to plugins | d68fc88:Sources/WmCore/Support/Config.swift:21-51,60,212-214,277; 5403fd7:Sources/WmCore/Support/Config.swift:167-171; 5403fd7:plugins/Panel/PanelSettings.swift:15-35; 5403fd7:docs/development.md:164; 5403fd7:README.md:158; 5403fd7:wm-settings.nix:196-202 |
| Nix core.panel.apps list rendered [panel.app.N]; core.panel.width / width-fraction (width-fraction no Nix range) | f49ff5e, 922b103 | canonical plugin.panel.app (one table per entry [plugin.panel.app.<n>]), plugin.panel.width 160..4096, plugin.panel.width-fraction 0..0.6; core.panel.* kept as alias rendering [panel]/[panel.app.N], width-fraction now 0..0.6; plugin tables via PluginSettings.tables(under:) | d68fc88:wm-settings.nix:65-84; d68fc88:wm-config.nix:40-56; 5403fd7:wm-settings.nix:64-83,145-164,196-202; 5403fd7:wm-config.nix:47-60,78-99; 5403fd7:Sources/WmCore/Support/PluginSettings.swift:100; 5403fd7:docs/development.md:162; 5403fd7:README.md:188 |
| rendered values: toString numbers (floats cut to 6 decimals), strings escaping only quote/backslash (raw newline), path via toString (not copied) | 5b0eb21 | rendered values are JSON scalars (builtins.toJSON shortest round-trip double, JSON escapes); a path interpolated first (copied to store, reference kept); lists of strings JSON | d68fc88:wm-config.nix:21-26; 5403fd7:wm-config.nix:7-27; commit 5b0eb21; 5403fd7:README.md:186-188 |

### Nix

| Before | Since | Now | Evidence |
|---|---|---|---|
| extraFrameworks ? [ ] added -framework flags build-wide | cb669fd | removed; importing a framework in Swift links it; extraFrameworks is an unexpected argument | d68fc88:default.nix:4; d68fc88:wm-build.nix:9,20; d68fc88:README.md:16,29; 5403fd7:default.nix:9-14; 5403fd7:README.md:43 |
| verify.nix took { callPackage, stdenv, swift, apple-sdk_14, pluginSources ? { } }; personal had no plugins/settings/barHost args | 410bccb, bf722a2 | verify.nix takes { callPackage, plugins ? null, pluginSources ? { }, settings ? null, barHost ? null }, all via mkProfile; same attrs minimal/default/fixture/personal/matrix; personal is the judged package | d68fc88:verify.nix:10-14; 5403fd7:verify.nix:12-22; 5403fd7:docs/development.md:58 |

### The layout of a plugin

| Before | Since | Now | Evidence |
|---|---|---|---|
| flat plugins/<Name>/*.swift; product vs suite by grep -L / grep -l PluginSelfTests; entry types read from source text | d4c1319 | plugin.json required at root (entry.daemon/bar type or null); product Swift at root only; suites under Tests/ (module <Name>Tests); directory without plugin.json refused; legacy reader deleted | d68fc88:wm-build.nix:86-105; 5403fd7:docs/development.md:104-110,126-136,144,198; 5403fd7:tools/plugin_manifest.py; 5403fd7:tools/plugin-list.py:68-70 |
| suite file SelfTest<Name>.swift beside Plugin.swift, identified by a PluginSelfTests mention | d4c1319 | suite file Tests/SelfTest<Name>.swift opening @testable import <Name>, extension <Entry>: PluginSelfTests | 5403fd7:docs/development.md:126-136,198; 5403fd7:tools/plugin_manifest.py:40-66 |
| WmCore built -enable-testing; suites did @testable import WmCore; suite compiled as module <Name> | d4c1319, cbd0d40 | no module compiled for testing; suite may only @testable import <Name> (first line of a Tests/ file); @testable import WmCore fails was not compiled for testing; @testable/@_spi refused elsewhere | d68fc88:wm-build.nix:76-84,104-113; 5403fd7:docs/development.md:140,147,198; 5403fd7:tools/plugin-list.py:19,60-61 |

### A plugin's module

| Before | Since | Now | Evidence |
|---|---|---|---|
| one module WmCore held SDK + Engine/WorkspaceStore/WindowCatalog/FocusController + CaptureManager + App/Server + BarMain; plugins import WmCore and name any public member | 4e19a8a, 5952d36, 4340eb2 | seven modules WmCore/WmKernel/WmDarwin/WmRuntime/WmBarHost/WmWidgets/WmSelfTests; a plugin sees WmCore and WmWidgets only; import WmKernel/WmDarwin/WmRuntime/WmBarHost -> no such module; Engine not in scope | d68fc88:wm-build.nix:69-84; 5403fd7:docs/development.md:140,210; 5403fd7:docs/files.md; 5403fd7:tools/targets.tsv |
| Ipc public members in WmCore: socketPath, ensureDirectory, Server, send, parseArguments, movedCommandNames | 2139193, 4e19a8a | only Ipc.Request/Ipc.Response stay in WmCore (IpcMessage.swift); socket/Server/send moved to 5403fd7:Sources/WmRuntime/Ipc.swift (not plugin-visible); parseArguments/movedCommandNames deleted, registry in 5403fd7:Sources/WmRuntime/CommandRegistry.swift (package) | d68fc88:Sources/WmCore/Support/Ipc.swift:4,9,64,170,251,255; 5403fd7:Sources/WmCore/Support/IpcMessage.swift:3-26; 5403fd7:Sources/WmRuntime/Ipc.swift:5,65,171; 5403fd7:Sources/WmRuntime/CommandRegistry.swift:48 |

### The host types a plugin reads

| Before | Since | Now | Evidence |
|---|---|---|---|
| PluginHost.applyFrame(_:_:on:forceSize:) wrote any window's frame | 5ca73d5 | removed; a plugin writes only its claimed floating window via OwnedWindow.applyFrame(_:on:forceSize:); transition provider via TransitionOperation.applyFrame; else engine FrameApplier/WindowWriter | d68fc88:Sources/WmCore/Contract/Plugin.swift:119; 5403fd7:Sources/WmCore/Contract/OwnedWindow.swift:33; 5403fd7:Sources/WmCore/Contract/Transition.swift:34; 5403fd7:docs/development.md:150; 5403fd7:docs/design.md:174 |
| PluginHost.dispatchFrame(_:_:on:forceSize:) -> Bool | 5ca73d5, 4caf380 | removed; TransitionOperation.dispatchFrame(_:forceSize:) -> Bool | d68fc88:Sources/WmCore/Contract/Plugin.swift:123; 5403fd7:Sources/WmCore/Contract/Transition.swift:38,49 |
| PluginHost.raise(_:) | 5ca73d5, 4caf380 | removed; TransitionOperation.raise(_:) for the transition provider only; no host/OwnedWindow raise | d68fc88:Sources/WmCore/Contract/Plugin.swift:128; 5403fd7:Sources/WmCore/Contract/Transition.swift:40; 5403fd7:Sources/WmCore/Contract/Plugin.swift:93-174 |
| PluginHost.parkFrame(for record: WindowRecord, monitor:corner:) -> Box | 5ca73d5 | removed; PluginHost.parkFrame(windowSize: (width: Double, height: Double), monitor:corner:) -> Box kept; OwnedWindow.parkFrame(monitor:corner:) -> Box? | d68fc88:Sources/WmCore/Contract/Plugin.swift:129-130; 5403fd7:Sources/WmCore/Contract/Plugin.swift:148; 5403fd7:Sources/WmCore/Contract/OwnedWindow.swift:39 |
| PluginHost.detachOwnedWindow(_ record: WindowRecord) | 5ca73d5 | removed; OwnedWindow.detach() -> Bool or PluginHost.releaseFloatingWindow(_ id:) | d68fc88:Sources/WmCore/Contract/Plugin.swift:144; 5403fd7:Sources/WmCore/Contract/OwnedWindow.swift:45; 5403fd7:Sources/WmCore/Contract/Plugin.swift:172 |
| PluginHost.claimFloatingWindow(_ id:) -> Bool | 5ca73d5 | -> OwnedWindow? (nil once stopped, and for the transition provider; second claim answers same window); OwnedWindow members answer false/nil after release or resign() | d68fc88:Sources/WmCore/Contract/Plugin.swift:142; 5403fd7:Sources/WmCore/Contract/Plugin.swift:165-170; 5403fd7:Sources/WmCore/Contract/OwnedWindow.swift:3-47; 5403fd7:docs/development.md:150 |
| PluginHost.add(pointer: PluginPointerSpec) -> Bool; PluginPointerSpec; d68fc88:Sources/WmCore/Contract/Pointer.swift; plugin wheel/click policy | 835b835 | removed; wheel consumed by core InputController; click/pointer hooks only InputExtension.holdsFocus()/releaseFocusHold(); chords, option taps and one hold stay | d68fc88:Sources/WmCore/Contract/Plugin.swift:118; d68fc88:Sources/WmCore/Contract/Pointer.swift:8-13; 5403fd7:docs/design.md:29,61; 5403fd7:Sources/WmRuntime/InputController.swift:345-347; 5403fd7:Sources/WmCore/Contract/Extension.swift:7-10; 5403fd7:Sources/WmCore/Contract/Plugin.swift:143-145 |
| claim(layoutExtension:)/claim(inputExtension:)/claim(transitionExtension:) callable at any time | c4b0a80 | construction only (init(context:)); outside refused false/nil with one stderr line naming the type; same rule for claim(overview:), claim(region:) | d68fc88:Sources/WmCore/Engine/PluginHost.swift:267-290; 5403fd7:Sources/WmKernel/Engine/PluginHost.swift:326-354,375-386,417; 5403fd7:docs/development.md:172 |
| registrations lasted the daemon's life; a stopped plugin was still asked (e.g. shutdownRestore) | c4b0a80 | PluginHostHandle.resign() after stop(): ends live transitions, claims, chords/taps/hold, layout override (detached; the pins it keeps stay in the plugin's state file, so a daemon stop forgets none), drop observation, decoration port, floating claims; later registrations refused; shutdownRestore from captured plan | 5403fd7:Sources/WmKernel/Engine/PluginHost.swift:36-60; 5403fd7:docs/development.md:174; 5403fd7:docs/design.md:175; commit c4b0a80 |
| kernel drew the drop outline; no plugin hook | 8f6d3cf, c4b0a80 | PluginHost.observeDropTargets(_:) -> DropObservation (DropTarget, nil on end; one per plugin; end()/resign() ends it); built-in DropIndicator plugin registers | 5403fd7:Sources/WmCore/Contract/Plugin.swift:159-163; 5403fd7:Sources/WmCore/Contract/DropObservation.swift:4; 5403fd7:Sources/WmCore/Contract/DropTarget.swift:7; 5403fd7:docs/development.md:178; 5403fd7:README.md:43 |
| overview was core, no claim; public overview status/model types in WmCore (EngineOverview etc.) | 9c2e866, 4497c25, 4e19a8a | PluginHost.claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)?; OverviewSource/OverviewPresenting in WmCore/Contract/Overview.swift; built-in Overview plugin claims; old kernel overview types in WmKernel/not plugin-visible | d68fc88:Sources/WmCore/Engine/EngineOverview.swift:519-532; 5403fd7:Sources/WmCore/Contract/Plugin.swift:108; 5403fd7:Sources/WmCore/Contract/Overview.swift:7,107; 5403fd7:docs/development.md:172 |
| panel was core (Config.panel); no region port | d0230bf, 0c1c537, f49ff5e | PluginHost.claim(region make:) -> Owner? and claim(region owner:) -> (any RegionSource)?; RegionExtension/RegionSource contract; built-in Panel plugin claims; Config holds no panel key | d68fc88:Sources/WmCore/Support/Config.swift:21-51,60; 5403fd7:Sources/WmCore/Contract/Plugin.swift:113-115; 5403fd7:Sources/WmCore/Contract/Region.swift:97,192; 5403fd7:Sources/WmCore/Support/Config.swift:167-171; 5403fd7:docs/development.md:172; 5403fd7:docs/design.md:175 |

### The model types a plugin reads

| Before | Since | Now | Evidence |
|---|---|---|---|
| WindowRecord stored public vars (ownerName, title, tilingMode, frame, frameObservedAt, offScreen, isNativeFullscreen, spaceID, writeFailures) and Workspace (id, grid, state, floating, overlayRetreat, graftedFrom, graftedOriginID, wasActiveOnOrigin) writable by plugins | b096d27 | public package(set) var (ownerName public internal(set)); plugin writes fail cannot assign to property ... setter is inaccessible; reads unchanged; writes via host operations / OwnedWindow | d68fc88:Sources/WmCore/Windows/AXKernel.swift:21-36; d68fc88:Sources/WmCore/Spaces/WorkspaceStore.swift:26-34; 5403fd7:Sources/WmCore/Model/WindowRecord.swift:21-36; 5403fd7:Sources/WmCore/Model/Workspace.swift:24-32; 5403fd7:docs/development.md:150 |
| Config.panel, Config.PanelConfig, Config.PanelAppConfig public in WmCore | f49ff5e | removed; plugin reads its own section via PluginSettings.tables(under:); region owner reads RegionSource.configuration; Config keeps no panel key | d68fc88:Sources/WmCore/Support/Config.swift:21-51,60; 5403fd7:Sources/WmCore/Support/Config.swift; 5403fd7:Sources/WmCore/Support/PluginSettings.swift:100; 5403fd7:Sources/WmCore/Contract/Plugin.swift:73-78; 5403fd7:Sources/WmCore/Contract/Region.swift:172; 5403fd7:docs/development.md:164 |
| AXKernel.parseWindowList(_ raw: CFArray) -> [CGWindowSnapshot] | aaa22b8 | WindowList.parse(_ raw: CFArray) -> [CGWindowSnapshot] | d68fc88:Sources/WmCore/Windows/AXKernel.swift:292; 5403fd7:Sources/WmCore/Model/WindowList.swift:22-55 |
| FocusController.focusedWindow(of appElement: AXUIElement) -> WindowId? | 04d60c9 | AXKernel.focusedWindow(of appElement: AXUIElement) -> WindowId? | d68fc88:Sources/WmCore/Windows/AXKernel.swift:482,629; 5403fd7:Sources/WmCore/Windows/AXKernel.swift:99 |
| AXKernel.windowList() -> [CGWindowSnapshot]? and AXKernel.windowCornerRadius(_ id: WindowId) -> Double? in WmCore | 4e19a8a, 3930749 | moved to 5403fd7:Sources/WmDarwin/AXKernel.swift (module WmDarwin, not plugin-visible); decode raw lists with WindowList.parse, read record corner radius via WindowRecord.serverCornerRadius(read:) | d68fc88:Sources/WmCore/Windows/AXKernel.swift:354,409; 5403fd7:Sources/WmDarwin/AXKernel.swift:85,140; 5403fd7:Sources/WmCore/Model/WindowRecord.swift:57; 5403fd7:docs/development.md:140 |
| TransitionPublication.init no operation; TransitionExtension.slide(_:on:settled:), cover(monitor:viewport:entries:reveal:settled:); provider wrote frames via host | 4caf380, 5ca73d5 | TransitionPublication.operation: TransitionOperation added; slide(_:operation:settled:), cover(monitor:viewport:entries:operation:reveal:settled:); frames/raise through TransitionOperation (id, monitor, isLive, applyFrame, dispatchFrame, raise); kernel ends each operation (settle, newer op, stop, 2s deadline) | d68fc88:Sources/WmCore/Contract/Transition.swift:25-53,76,81-87; 5403fd7:Sources/WmCore/Contract/Transition.swift:26-51,64-96,119-135; 5403fd7:docs/design.md:174 |

### The command line

| Before | Since | Now | Evidence |
|---|---|---|---|
| wm status extra / reload-config extra / prepare-restart extra / close extra ignored surplus words; panel took first word and dropped the rest | 2139193, 54ef95f | one command registry: a word the command's rule refuses prints usage + refusal, exit 2 before the daemon is asked | d68fc88:Sources/WmCore/Support/Ipc.swift:262-265; 5403fd7:README.md:96; 5403fd7:docs/development.md:166; 5403fd7:Sources/CLI/main.swift:27-30,58-65; 5403fd7:Sources/WmRuntime/CommandRegistry.swift:6-42 |
| no usage command (usage only on error to stderr, exit 2) | 2139193 | wm usage prints usage + every command on stdout, exit 0 | d68fc88:Sources/CLI/main.swift:34-60; 5403fd7:Sources/CLI/main.swift:53-56; 5403fd7:README.md:73; 5403fd7:docs/development.md:55 |
| --config PATH only as first two args; later --config passed through as command words | 2c40ca9 | --config PATH at the front once; after the command, twice, or without PATH -> usage stderr, exit 2 | d68fc88:Sources/WmCore/Daemon/Invocation.swift:5-11; 5403fd7:Sources/WmRuntime/Invocation.swift:10-22; 5403fd7:README.md:100; 5403fd7:docs/development.md:15 |
| settings package wrapper ran --add-flags --config <out>/share/wm/config.toml first; default ~/.config/mac-overflow-overview/config.toml | 2c40ca9 | wrapper --set-default WM_CONFIG <out>/share/wm/config.toml; precedence --config PATH > WM_CONFIG > ~/.config/mac-overflow-overview/config.toml | d68fc88:default.nix:53; d68fc88:Sources/CLI/main.swift:5; 5403fd7:wm-profile.nix:91; 5403fd7:Sources/CLI/main.swift:6-9; 5403fd7:README.md:100,115; 5403fd7:docs/development.md:15 |
| no check-config command (git grep check-config d68fc88: none) | 907ef9a, 2139193 | wm check-config [--config PATH]: exit 0 clean / 1 issue (missing/unreadable too); judges core keys, binds and plugin section claims, not keys inside a plugin section; a settings package build runs it | 5403fd7:Sources/CLI/CheckConfig.swift:5-33; 5403fd7:Sources/CLI/main.swift:49-51; 5403fd7:README.md:196-198; 5403fd7:wm-profile.nix:99 |
| panel was a core command (coreCommandNames) taking any words | 54ef95f | panel is a movedNames command owned by the Panel plugin, at most one word (missing = toggle); build without Panel -> unknown command, exit 2 | d68fc88:Sources/WmCore/Support/Ipc.swift:245,264-265; 5403fd7:plugins/Panel/Plugin.swift:13; 5403fd7:Sources/WmRuntime/CommandRegistry.swift:62-65; 5403fd7:README.md:91,98; 5403fd7:docs/development.md:166 |
| overview was a core command (fullscreen/zen/measure-corners already movedCommandNames) | 4497c25, 9c2e866 | overview joins movedNames, owned by the Overview plugin; build without it -> unknown command, exit 2 | d68fc88:Sources/WmCore/Support/Ipc.swift:245,251-253; 5403fd7:plugins/Overview/Plugin.swift:15; 5403fd7:Sources/WmRuntime/CommandRegistry.swift:65; 5403fd7:README.md:98 |
| wm bar with bar host linked (selected != []) but no bar half started lock/config/NSApp/timer | 5cf8a00 | BarMain.hasHalf(in:): no bar half -> one line, exit 0 before lock, config and NSApplication.shared | d68fc88:wm-build.nix:19; d68fc88:Sources/CLI/main.swift:24-27; 5403fd7:Sources/WmBarHost/StatusBar.swift:755-763; commit 5cf8a00 |

<!-- breaking-changes: end -->
## Before you switch

Back up what a rollback reads. The paths are wm's, whoever installs it; they were observed read-only on one Mac on 2026-12-16.

- `~/Library/Application Support/mac-overflow-overview/`: copy the whole directory. `state.json` (version 10) and `plugins/<Name>/state.json` are the state; the logs, the socket and the locks are recreated. A plugin of your own may keep files elsewhere: CapsOverlay's `caps-overlay.json` is in this directory, AgentMonitor's records are under `~/.local/state/mac-overflow-overview/agents`.
- `~/.config/mac-overflow-overview/config.toml`, when it is a file and not what the package carries. The module before this revision wrote it with `pkgs.writeText` and linked it there; this one carries the configuration in the package, as `share/wm/config.toml`.
- `~/Library/LaunchAgents/org.nix-community.home.wm.plist` and `org.nix-community.home.mac-bar.plist`. After a switch there is `org.nix-community.home.wm-bar.plist` instead of the bar's.
- The store paths of the running system and home: `/run/current-system`, `/nix/var/nix/profiles/system-*-link`, and the Home Manager generation that `~/.local/state/home-manager/gcroots/current-home` names. They stay until rollback is ruled out.

## What to do

1. Move the pin and the module change together. wm comes as a flake input, the module is this repository's (`darwinHomeManagerModules`), and the personal values are values of its `services.wm.settings`. The lock node is written by `nix flake lock` after a push, never by a script.
2. Bring each plugin of your own to the layout of [Writing a plugin](development.md#writing-a-plugin): a `plugin.json` manifest, its suite under `Tests/`, and the host and model types of this revision. Build it alone first: `nix-build -E 'with import <nixpkgs> {}; callPackage ./default.nix { pluginSources.<Name> = ./path; plugins = [ "<Name>" ]; }'` names what does not compile.
3. Compare the configuration key for key. A key that is gone is refused by name at evaluation; a key that stays keeps its value. The old module's 33 keys and the new schema's 32 differ in one dead key (`capture.idle-frame-interval-ms`); a table's index (`panel.app.0`, `panel.app.1`) is a name that follows the file's order, not a value.
4. Build the candidate's activation package without switching it, and read the home where it is installed: `home-manager/read.sh` takes the home's directory and its profile directory. What runs only in a real session (the daemon at the consumer, the panel, the Accessibility grant) is for a dedicated login, not for the machine you are working on.

## Rolling back

Home Manager runs as a nix-darwin module on the machine observed, so the rollback is the system's: `sudo darwin-rebuild switch --rollback`, or `--switch-generation N`.

- **The jobs.** The old generation's activation ends the new daemon first (`wm prepare-restart`), then boots `wm-bar` out and removes its plist, installs `mac-bar`, and kickstarts `mac-bar` and `wm`. The label of the daemon's job, `org.nix-community.home.wm`, is the same in both generations; that the old bar does not meet the new one is the old activation's removal of the plist, not a different label. A drill that restores plists by hand must boot the other bar out: two bars loaded is the hazard.
- **The state.** The candidate may leave a `state.json` newer than the old build reads. wm's own answer to a state it cannot load is a rebuild from the live windows, not an error; the layout is what gets lost. To keep it: stop the daemon, put the saved `state.json` and plugin state back, then switch the old generation.
- **Not a target.** `~/.local/state/nix/profiles/home-manager` named a generation of August on the machine observed, not the current one. The current one is `current-home`.

## What stays

`StatePersistenceMigration` decodes versions 1 to 9 into 10, with the fixtures of `SelfTestPersistence` holding each. A daemon of this revision reads the state of the pin as it is. Version 11 would fail to decode and the engine would rebuild from the live windows: a new version takes its decoder, and the nine stay.
