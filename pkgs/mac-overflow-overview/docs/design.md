# Design of mac-overflow-overview

This document explains how `mac-overflow-overview` is designed: what the current code does, why it does it that way, and what to watch for when you change it. Facts you look up (commands, configuration keys) are in the [README](../README.md), and the default key bindings are `KeyBindings.default` (`Sources/OverflowKit/Engine/KeyBindings.swift`). A `path:line` is relative to `pkgs/mac-overflow-overview/`.

## Overview

`mac-overflow-overview` is a window manager for macOS. It reproduces the layout model of the Hyprland `overflow-columns` plugin (columns laid out sideways, workspaces parked off-screen, pan) with the Accessibility API (AX) and off-screen parking. It does not disable SIP and it cannot own a compositor, so it moves the windows of other apps through AX and fills in the visuals with its own panels.

The daemon owns one model (monitors, workspaces, window membership) and that model is the only source of truth. The real position of a window is the result of a race between what the daemon writes and what the app asserts, so every write is verified and reconcile brings the model and the screen back together. Features that are not core window placement live in `plugins/` as plugins and the nix build selects them.

Apple owns the windows and the pixels; this repository owns a model and reaches the windows as a client of six APIs:

![The window manager and Apple's window server](diagrams/window-manager-and-macos.svg)

## Key concepts

- **`WindowId`**. A `CGWindowID`. The WindowServer assigns it for the lifetime of the window. It survives a daemon restart, so it is also the key in `state.json`.
- **`WindowRecord` and `WindowCatalog`** (`Sources/OverflowKit/Windows/WindowCatalog.swift:51`). The ledger of windows as the window server reports them. It holds the last known frame, the adoption class, and the scan generation. Floating claims are stored per owner in a `[WindowId: Set<String>]` and `floatingWindowIDs` is the union.
- **`Box`** (`Sources/OverflowKit/Model/Geometry.swift:13`). An integer rectangle in screen coordinates. Layout math runs on `Double` and rounds at the last moment before a write.
- **`WorkspaceState`** (`Sources/OverflowKit/Model/Model.swift:86`) and **`LayoutPolicy`** (`:53`). The column structure of one workspace, its viewport, focus, floating, maximized and zen state, and the policy such as the number of visible columns. All pure layout math is in static functions of `Model.swift` (`planMove`, `planInsertion`, `reconcile`, `pageAtViewport`).
- **`WorkspaceStore`** (`Sources/OverflowKit/Spaces/WorkspaceStore.swift:22`). The workspaces of each monitor and the active one. Monitor × workspace is the canonical unit of membership.
- **`MonitorInfo` and `DisplayIdentity`** (`Sources/OverflowKit/Model/MonitorInfo.swift:7`). The id, UUID and work area read from `NSScreen`. `DisplayIdentity` is the persistence key; a display without a UUID gets one derived from its runtime id.
- **Publication and generation** (`Sources/OverflowKit/Engine/LayoutPublication.swift`). One layout change, from the frame writes through verification to settle, is one publication. `LayoutGenerationSequence` (`:17`) issues a generation per monitor and `LayoutPublicationCoordinator` (`:29`) judges the outcome as `commit`, `fallback` or `ignore` (`:45`).
- **`Animator` and `FrameApplier`** (`Sources/OverflowKit/Engine/Animator.swift:50`, `Sources/OverflowKit/Engine/FrameApplier.swift:5`). `Animator` drives the interpolation ticks and excludes animations per `Kind` (glide, workspaceSlide). `FrameApplier` coalesces to the latest target per window, writes through the AX lane, and verifies.
- **AX lane** (`Sources/OverflowKit/Windows/AXKernel.swift`). A serial queue per pid. AX calls to one app are serialized there and run in parallel across apps. Each call carries the 20 ms `AXUIElementSetMessagingTimeout` (`:208`).
- **Slide proxy** (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:3`). Makes a workspace switch look smooth with a panel of snapshots before the real windows move. Capture has a 150 ms hard deadline; past it, the switch falls back to an immediate real publication.
- **Blind session** (`Sources/OverflowKit/Spaces/SessionSight.swift:4`). Between a screen lock and fast user switching, AX stops seeing windows. While `SessionSight.blind` holds, a disappearance is not a close, the model is not healed, and `state.json` is not written.
- **Plugin** (`Sources/OverflowKit/Contract/Plugin.swift`). `OverflowPlugin` has `init(context:)`, `start`, `stop`, `prewarm` and `reload(context:)`. `PluginContext` carries `host` (`PluginHostHandle`, `Sources/OverflowKit/Engine/PluginHost.swift`) and `settings` (`PluginSettings`, `Sources/OverflowKit/Support/PluginSettings.swift`). `host` registers chords and option taps, and claims floating windows. `settings` is the cursor over `[plugin.<name>]` and reports unread keys. `BarPlugin` (`Sources/OverflowKit/Contract/BarPlugin.swift`) is the bar half: `init(context:)` over a `BarContext`, `start`, `stop` and `makeItem(for:)`; the bar process constructs it.
- **`ConfigLoad`** (`Sources/OverflowKit/Support/SettingsDocument.swift:19`). The result of `Config.load(path:)` (`Sources/OverflowKit/Support/Config.swift:98`): the config, the list of issues and the lines of each section. It throws only when the file cannot be read.
- **Chord and `KeyMap`** (`Sources/OverflowKit/Contract/Chord.swift`, `Sources/OverflowKit/UI/KeyMap.swift`). A chord is a key with any of four modifiers (Command, Option, Control, Shift). One rule looks chords up in order: the user's `[binds]`, plugin chords, then `KeyBindings.default` (`Sources/OverflowKit/Engine/KeyBindings.swift:50`).

## How it works

### The channels to Apple's window server

Apple owns the windows. The WindowServer holds the real frames, the Spaces and the menu bar, and every app sets the frame of its own windows. This window manager owns a model (`Engine`, `Sources/OverflowKit/Engine/Engine.swift`) and reaches the windows through the channels of the diagram. [Other window managers on the same channels](other-window-managers.md) draws AeroSpace, yabai, rift and yashiki in the same three bands for comparison. Every Accessibility constant the daemon handles has a row in `tools/apple-api-dispositions.tsv`.

- Accessibility, read and write (`Sources/OverflowKit/Windows/AXKernel.swift`). The daemon reads role, subrole, position, size, title and the focused window of each app's tree, and writes position and size with `AXUIElementSetAttributeValue` on a serial lane per pid with a 20 ms timeout (`:208`). It presses a window's close button (`kAXPressAction`, `Sources/OverflowKit/Engine/EngineFocus.swift:599`) and raises once before a focus write, because kitty ignores the focus write (`:476`). `AXIsProcessTrustedWithOptions` (`:216`) asks for the permission once.
- Accessibility notifications (`Sources/OverflowKit/Windows/WindowObserver.swift:192`). One `AXObserver` per app delivers the seventeen handled notifications, from window created and destroyed to app hidden and shown. A destroy notification arrives before the WindowServer drops the window, so a destroy is probed before it is believed (see "Window creation and destruction").
- The window list (`CGWindowListCopyWindowInfo`, `Sources/OverflowKit/Windows/AXKernel.swift:312`). Ids, frames and owner names as the WindowServer sees them: the 2 s scan (`WindowCatalog.refreshAsync`, `Sources/OverflowKit/Windows/WindowCatalog.swift:128`), the probe 50 ms after a write (`FrameApplier`), the liveness probe of a destroy, the bar's menu-bar band (`Sources/OverflowKit/Bar/StatusBar.swift:325`) and the caps overlay plugin's query of its own window (`plugins/CapsOverlay/CapsOverlay.swift:25`).
- Input (`CGEvent.tapCreate`, `Sources/OverflowKit/UI/InputController.swift:173`). One event tap of the daemon sees keys, the wheel and drags; Option is the mouse chord modifier, and the core counts its 2-tap and 3-tap into the request of the plugin that registered the count. The `Ipc` socket of the CLI is the second entry.
- Pixels (`SCStream`, `Sources/OverflowKit/Windows/Capture.swift:477`). ScreenCaptureKit supplies the snapshots of the slide cover and the thumbnails of the overview; the stream exists only while the overview is open.
- The WM's own windows (`NSPanel`). The slide cover (`Sources/OverflowKit/Slide/WorkspaceSlide.swift:412`), the overview (`OverlayPanel`, `Sources/OverflowKit/UI/Overlay.swift:1006`), the active border (`Sources/OverflowKit/UI/ActiveBorder.swift:399`), the side panel button (`Sources/OverflowKit/UI/SidePanelButton.swift:111`), the bar (`Sources/OverflowKit/Bar/StatusBar.swift:132`) and the wallpaper picker of the `wallpaper` plugin (`plugins/Wallpaper/WallpaperPanel.swift:236`) are windows like any other, composited by the WindowServer at levels the daemon picks (`mainMenu` for the bar, `:5`). The menu-bar band gives the bar no pointer events, so the bar polls the pointer at 20 Hz (`:212`).
- Notifications of the system (`NSWorkspace`, `NSScreen`). Space changed, app launched and terminated, screen parameters changed, session active and resigned, sleep and wake tell the daemon that the world under the model moved (`Sources/OverflowKit/UI/InputController.swift:208`, `Sources/OverflowKit/Windows/WindowObserver.swift:243`). A lock is not announced as a window event; `SessionSight` (`Sources/OverflowKit/Spaces/SessionSight.swift:9`) reads `CGSSessionScreenIsLocked` on its own.
- Permissions are macOS user state (TCC), granted by hand to a stable identity. `pkgs/mac-overflow-accessibility-host.nix` builds the broker app `mac-overflow-overview-host.app`; launchd starts it and it starts the daemon as its child, so the Accessibility grant survives every Nix rebuild of the daemon. Screen Recording is requested by the first `overview on` and Automation by the first wallpaper change (README, "有効化する").

### Startup

`Sources/CLI/main.swift` passes `InstalledPlugins.plugins` (`Sources/CLI/InstalledPlugins.swift`, generated by `tools/plugin-list.py --emit-swift`) to `App.runDaemon` (`:36`) and to `App.runBar` (`:41`). `Daemon/Invocation.swift` reads `--config PATH` only at the front of the command line.

The daemon (`Sources/OverflowKit/Daemon/DaemonMain.swift`) loads the config, registers the `static var commands` of each plugin before construction (`:98-101`) and constructs the plugins with a `PluginContext` (`:103-108`). `Engine.start` (`Sources/OverflowKit/Engine/Engine.swift:338`) arms the reconcile timer (2 s, `:355`); then the daemon calls each plugin's `start` (`Daemon/DaemonMain.swift:164`) and `prewarm` (`:202`). Shutdown runs the reverse order, and `prepare-restart` (`:249`) first saves state and restores windows.

The bar is a separate process (`App.runBar`, `Sources/CLI/main.swift:41`). It holds the panels, the popup and the items of its bar plugins; the clock and the calendar are the `BarClock` plugin's `.center` and `.body` items. It constructs every entry that has a bar half (`BarPlugin`, `Sources/OverflowKit/Contract/BarPlugin.swift`) with a `BarContext` over that plugin's settings, builds the panels, then starts the plugins in order and stops them reversed; the plugins' items fill the five slots in plugin order.

### From input to frame

![From input to frame](diagrams/input-to-frame.svg)

- Input is owned by one CGEvent tap of the daemon itself (`Sources/OverflowKit/UI/InputController.swift`). The mouse chord modifier is Option. Key chords resolve through `KeyMap` and flow into the same dispatcher as IPC. An Option tap is counted by `OptionTapWatch` and handed to the plugin that registered the count as its own request, the way a chord is. A held alphanumeric key is a home-row chord; a fast tap re-sends a synthesized event only so that the input method switch survives.
- Every structural change goes through a pure function of `Model` that returns a new state, which `Engine` adopts. `Engine.resolveTargetBoxes` (`Sources/OverflowKit/Engine/Engine.swift:497`) produces each window's on-screen target. Maximize, zen, the caps overlay retreat and parking are applied there as box substitutions; the column model stays intact.
- `Engine.alignBoxPreservingSize` (`:483`) rounds position and size separately. Rounding each edge on its own resizes a window by 1 px on every pan and a terminal reflows.
- `FrameApplier` coalesces to the latest target per window. Unchanged frames and superseded frames are not written. A write's `success` does not prove that the app applied the frame, so 50 ms later the window server is probed; a mismatch is written again up to twice, then the app's frame is accepted (`FrameApplier.isConstrained`).
- A publication completes when its animation completes. `LayoutPublicationCoordinator.complete` returns `commit` (settle on that target), `fallback` (settle everything) or `ignore`. The completion of a superseded publication never interrupts a slide in flight.
- `InteractionLatencyPolicy` (`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift`) holds the budgets: 100 ms from input to the first interpolated frame (`endToEndSeconds`), 100 ms as the longest animation, a 20 ms AX call timeout with 25 ms shared inside one publication for one pid (floor 8 ms). `duration-ms = 0` is the default and applies the frame at once.

### Window creation and destruction

![Window creation and destruction](diagrams/window-lifecycle.svg)

- Adoption has three entries: the created notification, the targeted probe at app launch, and lone adoption during reconcile. All of them classify with `WindowCatalog.classifyCreated` (`Sources/OverflowKit/Windows/WindowCatalog.swift:482`) and enter through `Engine.adoptCreatedWindow` (`Sources/OverflowKit/Engine/EngineEvents.swift:214`). A standard subrole costs two AX reads; the frame and the owner name come from the window server query (`NewWindowDraft`, `:6`).
- A new window itself does not animate. Its target frame is published at once (`Engine.relayoutSnapSplit`, `Sources/OverflowKit/Engine/Engine.swift:649`) and only the neighbors reflow. The target is written again 0.6 s later (`EngineEvents.swift:273`) to beat the app's own appearance animation.
- Destruction is probe-first. An AX destroy notification arrives before the window server drops the window. A liveness probe for the single window runs on a dedicated queue; if the window is still alive the notification is discarded as a destroy-and-recreate morph. Once confirmed, `WindowCatalog.forget` (`:440`) removes that one record. Chromium apps rebuild their AX tree on an AX write, so the window is alive after a destroy notification. A dock window is re-verified against the full window list.
- The movement of a new window is not read as a drag during `DragGate.minimumAge` (0.65 s, `Sources/OverflowKit/Engine/Engine.swift:787`). A border resize is classified by the observed size, not by the notification kind (`WindowChangeInterpreter.isResizeObservation`, `Sources/OverflowKit/Engine/WindowChangeInterpreter.swift:105`). Only one window is armed as a drag at a time (`mayArmDrag`, `:91`).

The states of one window, as a TLA+ model reaches them. The model keeps the protocol of `WindowCatalog.classifyCreated`, `Engine.adoptCreatedWindow`, `Engine.windowDestroyedNow` (`Sources/OverflowKit/Engine/EngineEvents.swift:352`), the 2 s scan with `PresencePolicy.verdict` and `SessionSight.blind`. Two counted windows stand for the rest of the desktop, so the model tells a window that vanishes alone from one that vanishes with a majority.

![The states of a window](diagrams/window-states.svg)

- Rules that hold in every reachable state: a standard window the window server lists is tracked by the next scan when the session is sighted (`StandardWindowIsPlaced`); a window classified as other is never tracked (`OtherWindowIsNeverTracked`); a window the window server lost is forgotten by the next scan unless a vanished majority is being kept (`VanishedIsForgottenOrWaiting`); a majority is kept for three passes at most (`StreakIsBounded`). TLC checked them on 319 states and 1409 steps and found no deadlock.
- The chart leaves out what the model leaves out: the frame a placed window gets, parking, focus, several monitors, and the adoption that waits for a slide in flight (the switch model below). The blind guards on `healModel` and on `snapshotForPersistence` (`Sources/OverflowKit/Engine/EnginePersistence.swift:94`) are single conditions and are not modelled.

### Workspace switches and pan

- A switch moves the snapshot panel first through `WorkspaceSlideProxy` while the real publication proceeds under the cover. If the next switch arrives while the proxy runs, `finishNow()` (`Sources/OverflowKit/Slide/WorkspaceSlide.swift:248`) lands the current one before it starts. `Engine.slideInFlight` (`Sources/OverflowKit/Engine/EngineSlide.swift:4`) unifies AX animations and the proxy under one truth; reconcile, the launch probe, drag interpretation and the follow-mouse gate all look at it.
- An empty workspace exists only while you are on it. It is pruned when a switch lands, and the next switch target is chosen by workspace id, not by index.
- `Engine.pan(monitorID:direction:steps:)` (`Sources/OverflowKit/Engine/EngineNavigation.swift:312`) applies a pan as one mutation. `Engine.panSlidePlan` (`Sources/OverflowKit/Engine/EngineSlide.swift:57`) stages the entering column on a 1 pt strip at the side edge and slides it in, while the leaving column slides to the strip on the opposite side. The publication's settle writes the parked frames. The end of a workspace is a vertical slide, the same as a switch.
- `Parker.parkedFrame` (`Sources/OverflowKit/Engine/Parker.swift:5`) produces a parked frame. The WindowServer forces a visible 40 × 28 pt sliver on a window that is fully off-screen, so the frame intersects the bottom corner by 1 pt. `ParkCorner` (`Sources/OverflowKit/Contract/Parking.swift`) picks the corner. The vertical tolerance of the parked zone is `parkZoneBottomTolerance` (30 pt, `Parker.swift:50`).

The states of one switch on one monitor, as a TLA+ model reaches them. The model keeps the protocol of `WorkspaceSlideProxy`, `WorkspaceSlide` and `Engine.slideInFlight`: the snapshots with their 150 ms deadline, the cover, the real publication under the cover, a pan during the slide, and a second switch that arrives while the first one moves.

![The states of a workspace switch](diagrams/switch-states.svg)

- Rules that hold in every reachable state: when nothing moves, the screen shows the workspace you selected and no cover is up (`StillShowsSelection`, `NoCoverWhenStill`); the cover is up only while a switch is in flight (`CoverOnlyInFlight`); the latest publication of a monitor is one that has not completed, so a superseded switch never lands last (`LatestIsPending`). TLC checked them on 24 states and 80 steps, with the generation counter bounded.
- The chart leaves out the real window moves under the cover (see "From input to frame"), animations other than the slide, several monitors, and RB-19, the race inside `WorkspaceSlideProxy.slides`, which is a race within one state and not a state.

### Focus intent

`FocusArbiter` (`Sources/OverflowKit/Engine/FocusArbiter.swift`) holds the focus intent. When the daemon writes focus and the app activates, the focus event of the old key window arrives first (the echo). While an intent lives (`intentWindow`, 3 s, `:4`), a report of another window of the same app is ignored as an echo and the intent is written again up to twice. `AXRaise` is allowed only for windows of the active workspace (`raiseEligible`, `:126`). kitty silently ignores a write to `kAXFocusedWindowAttribute`, so `AXKernel.focus(_:raise:)` (`Sources/OverflowKit/Windows/AXKernel.swift:464`) raises once before the write.

The states of the intent, as a TLA+ model reaches them. The model keeps the protocol of `FocusArbiter` and `Engine.acknowledgeFocusReport` (`Sources/OverflowKit/Engine/EngineFocus.swift:10`) with four windows: `a`, `b` and `d` of one app on the first workspace (`d` parked, never a close successor) and `c` of another app on the second workspace. One tick is about a second; the intent lives two ticks and a selection one.

![The states of a focus intent](diagrams/focus-states.svg)

- Rules that hold in every reachable state: a window of a workspace that is not active is never raised (`NoIneligibleRaise`); once the intent has expired the daemon stops asking (`NoStaleReassert`); closing the focused window leaves the focus on a sibling of the active workspace, whatever the app reports meanwhile (`CloseKeepsSuccessor`); the daemon reasserts at most twice and repairs at most twice, and an intent never outlives its window or its workspace (`IntentBounds`); a pick on another workspace ends in a switch and an ask, never in a pending selection beside an intent (`SelectedCrossWorkspaceAsks`). TLC checked them on 34,208 states.
- A workspace switch drops the intent, the selection and the close context (`Sources/OverflowKit/Engine/EngineNavigation.swift:294`, `closeContextWork`, `Sources/OverflowKit/Engine/EngineContextWork.swift:94`). `IntentBounds` needs it: without the drop an intent outlives its workspace when the Space changes under it.
- The lock screen changes one thing: time keeps passing, so an intent expires while the screen is locked, and the echo that arrives after the unlock is not reasserted. The chart leaves out panels, the pending request `FocusController` cancels, several monitors, and the anchor choice of zen and maximized layouts.

### Overview

- Open and close go through `Engine.setOverview(open:monitorID:)` (`Sources/OverflowKit/Engine/EngineOverview.swift:248`). The card column draws only workspaces that exist (`overviewWorkspaces`, `:53`; `OverviewModel.planContent`, `Sources/OverflowKit/Model/OverviewModel.swift:170`). An empty workspace gets no card.
- Capture takes the native resolution and downsamples on its own with `.high` (`Sources/OverflowKit/Windows/Capture.swift:64`, `:67`). ScreenCaptureKit ignores a hint and decodes at an intermediate resolution. Capture starts with the windows of the active workspace.
- A drag preview comes from `planOverviewDrop` (`:104`), a pure function of the model, and the drop is applied by `overviewDrop` (`:136`) as one mutation. The drop point is the card's center when the pointer is outside the card and the pointer position when it is inside (`EngineGestures.dropJudgingPoint`, `Sources/OverflowKit/Engine/EngineGestures.swift:159`). `commitOverviewSelection` (`:224`) makes the keyboard selection agree with focus and with the pan of the tiling area.
- The panel is not destroyed on close. `OverviewCoordinator.prewarm()` (`Sources/OverflowKit/UI/Overlay.swift:84`) opens each monitor's panel once, invisible, at startup, so the first display cost is paid at startup.
- The dock windows of the side panel are outside the workspace model. `EnginePanel.panelReservedWidth` (`Sources/OverflowKit/Engine/EnginePanel.swift:18`) computes the reserved width from the monitor's `[panel] width-fraction` and `width`, and `tilingArea` (`Sources/OverflowKit/Engine/Engine.swift:410`) subtracts it. Adoption requires a type match, a standard subrole, no membership in another monitor's workspace, and no entry in `floatingWindowIDs`.

### Reconcile

Reconcile runs every 2 s (`Sources/OverflowKit/Engine/Engine.swift:355`). The read phase (`WindowCatalog.refreshAsync`, `Sources/OverflowKit/Windows/WindowCatalog.swift:128`) runs on the scan queue; only the apply phase returns to main. `Engine.shouldDeferReconcile` (`:329`) defers the apply to the next tick right after input and while unwritten frames remain.

- `healModel` (`Sources/OverflowKit/Engine/EnginePublication.swift:5`) recovers tiled and floating windows without an owner and returns windows that escaped to the screen from an inactive workspace or from outside the page to their parked frame. The workspace selection and the stored floating frame are kept.
- `observeKnownApps` (`Sources/OverflowKit/Engine/EngineReconcile.swift:406`) inspects the AXObserver registrations. A registration is committed only when both adds succeed, and `rearmApp` (`Sources/OverflowKit/Windows/WindowObserver.swift:291`) removes before it adds so the first registration has a meaningful result.
- `adoptFrontmostFocus` (`:143`) adopts only an explicit selection as an external focus. A focus report alone is not a selection.

### Displays and the session

- A rebuild of the display list (`rebuildFromWindows`, `Sources/OverflowKit/Engine/EngineReconcile.swift:5`) ignores an empty list as a transient state. Non-empty workspaces of a departed context are grafted onto a surviving display (`Sources/OverflowKit/Engine/EngineDisplays.swift:24`, `graftedFrom`).
- While blind, a window disappearance is not a close however many passes go by (`PresencePolicy.verdict`, `Sources/OverflowKit/Model/Presence.swift:14`). `healModel` does not strip an id the catalog lacks. `snapshotForPersistence` (`Sources/OverflowKit/Engine/EnginePersistence.swift:94`) skips the write. `Engine.restorePlan` (`:270`) decides a restore, and a restore while blind installs the snapshot unfiltered.
- Persistence writes the whole model to `state.json` (`StatePersistence`, `Sources/OverflowKit/Persistence/StatePersistence.swift`). The schema is `currentVersion` (10, `:4`); `StatePersistenceMigration` decodes older shapes into the current `Snapshot`.

### Plugin lifecycle

Seven plugins ship in `plugins/`, each one directory and one module whose `Feature` declaration names its halves; `tools/plugin-list.py` reads that declaration and the nix build selects the modules.

| Plugin | Half | Owns | Keys |
| --- | --- | --- | --- |
| `AgentMonitor` (`plugins/AgentMonitor/Plugin.swift:4`) | bar | the agent cards on the strip and in the popup, the process scans over `ps`, the pi integration file | `plugin.agent-monitor.remote-hosts` |
| `BarClock` (`plugins/BarClock/Plugin.swift:4`) | bar | the clock on the strip's centre and the calendar in the popup's body | none |
| `CapsOverlay` (`plugins/CapsOverlay/Plugin.swift:5`) | daemon | the caps overlay decision: AX reads and writes on the frontmost app, the window list query, the app launch | `plugin.caps-overlay.bundle-identifier`, `.enabled`, `.launch-argument` |
| `ControllerMode` (`plugins/ControllerMode/Plugin.swift:5`) | bar | the controller mode card and its one-second poll of the companion's socket | none |
| `Dns` (`plugins/Dns/Plugin.swift:4`) | bar | the `DNS` heading and the provider cards over `networksetup`, `dig` and `scutil` | none |
| `Launcher` (`plugins/Launcher/Plugin.swift:5`) | daemon | the Option tap launch actions: two tap counts, each an app, an argument list and a no-match fallback | `plugin.launcher.*` |
| `Wallpaper` (`plugins/Wallpaper/Plugin.swift:4`) | daemon | the wallpaper panel: the picker and the apply script through `osascript` | `plugin.wallpaper.directory` |

![Plugin lifecycle](diagrams/plugin-lifecycle.svg)

- The daemon constructs daemon halves and the bar constructs bar halves. Commands are registered before construction and chords and option taps during construction with `host.add(chord:)` and `host.add(optionTap:)` (`Sources/OverflowKit/Engine/PluginHost.swift:93`). `Engine.PluginChords.add(_:owner:)` (`Sources/OverflowKit/Engine/PluginChords.swift:15`) refuses a default chord, an alphanumeric key and a second owner of the same chord. `Engine.PluginTaps.add(_:owner:)` (`Sources/OverflowKit/Engine/PluginTaps.swift:11`) refuses a tap count outside 2 and 3 and a second owner of the same count.
- Settings are read through the `PluginSettings` cursor. A bad line becomes one `ConfigIssue` and only that key falls back to its default. Keys nobody reads are reported as unread, and a section nobody claims is reported once by `ConfigLoad.unclaimedSections(plugins:)` (`Sources/OverflowKit/Support/SettingsDocument.swift:75`). `reload-config` passes a new cursor with `reload(context:)`.
- A floating claim goes through `claimFloatingWindow` (`Sources/OverflowKit/Engine/PluginHost.swift:125`) and `releaseFloatingWindow` (`:129`) of `PluginHostHandle`. The owner name is fixed when the handle is built. A claim survives the plugin's `stop` and `start`. A window the caps overlay claimed is excluded from side panel adoption.

The bar half has its own lifetime, from construction to shutdown:

![Bar plugin lifecycle](diagrams/bar-plugin-lifecycle.svg)

- `BarMain.run` constructs each bar half with `init(context:)` in plugin order (`Sources/OverflowKit/Bar/StatusBar.swift:773`), `BarController.start` builds the panels (`:51`, `:111`) and calls `start` in order (`:84`, `:86`); a press on the `.center` item's frame reaches `showPopup` (`:329`), which asks every plugin for its `.body`, `.heading` and `.section` item (`:332-334`) and opens nothing when no column exists (`:342`); `PopupView.title` takes the `.body` item's `popupTitle`, else the first non-nil `.heading` or `.section` item's, else nil, and `draw` renders that title's symbol and label and always draws the separator line; `PopupView.setBarItems` (`:680`) places them and calls `shown()` (`:736`), which starts the item's work (the DNS read and measure, the controller's one-second poll); the close calls `removeBarItems` (`:386`, `:691`) and `hidden()` (`:695`), which stops it; `stop` runs reversed (`:69`, `:90`, `:92`).

### From the nix build to the binary

![From the nix build to the binary](diagrams/nix-build.svg)

`pkgs/mac-overflow-overview.nix` is the entry and `pkgs/mac-overflow-overview-build.nix` is the Swift derivation.

- `src` is a fileset that copies only `Sources`, `plugins`, `tools`, `tests`, `README.md`, `docs/development.md`, `Package.swift` and `embed-svg.py` into the store. The build copies the working tree at evaluation time, so run a nix build on a clean tree.
- An external plugin is passed as `pluginSources.<Name>` and the build copies it to `external/<Name>/`. Plugins compile against `modules/api` (`OverflowKit` and `OverflowSelfTests`) only and link into the one binary. `OverflowKit` is compiled with `-enable-testing` and plugins without it. The internal declarations of the kit are invisible to plugins.
- `checkPhase` runs `embed-svg.py --check` (each plugin's committed asset file against its `Assets/`, under `plugins/<Name>` or else `external/<Name>`), the tool `--self-test` and `--check` (`plugin-list.py`, `plugin-api.py`, `layer-gate.py`, `readme-tables.py`, `apple-api.py`, `nix-settings.py`, `layout.py`), the api probes (five probes that touch the core's internals from a plugin must be rejected) and the compile of `tests/fixture-plugin`.
- With `settings`, the entry adds `share/mac-overflow-overview/config.toml` and a wrapper with `--config` to the build output (`pkgs/mac-overflow-overview-config.nix`). `installPhase` copies the integrations a selected plugin carries under `plugins/<Name>/integrations/` or `external/<Name>/integrations/` to `share/mac-overflow-overview/<Name>/integrations/`, and the wrapper copies the bare build's `share/` into the output instead of linking it, so that directory sits beside `config.toml`; an assertion fails the wrapper when a child of the bare build's `share/mac-overflow-overview/` is missing. `settings` is evaluated against the generated schema (`pkgs/mac-overflow-overview-settings.nix`, produced by `tools/nix-settings.py` from the key table of `Config.swift`); an unknown key or a type mismatch is an evaluation error. The Swift build is reused.

## Gotchas

- An unconditional `AXRaise` on several windows of one app switches the WindowServer key window at once even when the focused id in the model did not change, and a key event in flight goes to another window. Route every raise through `FocusArbiter.raiseEligible`.
- Caps Lock is a plugin chord. The core tap (`Sources/OverflowKit/UI/InputController.swift:102`, `:414`, `:445`) consumes the key, then re-sends a corrected flagsChanged without alpha-shift to reset the HID latch. Swallowing the key alone leaves the caps flag on every later keyDown.
- `FrameApplier.pending` (the echo table) is read from the observer thread, so a lock guards it. Self-test fixtures also hand the engine snapshots (`FixtureWorld`, `Sources/OverflowSelfTests/SelfTestFaultsCatalog.swift`). Reading an unspecialized stdlib `Set` or `Dictionary` during a mutation crashes.
- A self-test engine does not observe the session. `SelfTest.isolatedEngine` (`Sources/OverflowSelfTests/SelfTestDisplayIsolation.swift`) injects nil for the pointer. An engine that reads the real pointer fails depending on the session being used, because the settle of `pan` hands focus to the window under the pointer.
- `SCStream.startCapture` is serialized inside ScreenCaptureKit at about 18 ms intervals. With many windows the last thumbnails arrive late, so `capture.startOrder` (`Sources/OverflowKit/Windows/Capture.swift:67`) starts with the windows of the active workspace.
- macOS 26 creates a 66 × 20 pt `AXDialog` at the top-left of each window when capture starts (a mirror of the title bar control). `WindowCatalog.isThemeWidgetControlMirror` (`:540`) classifies it `.unmanaged`. Without that the overview gains small squares.
- The real frame of a parked window lands at `bottom - 28` for its top (the WindowServer's vertical clamp). The parked zone test uses `Parker.parkZoneBottomTolerance` (30 pt).
- `catalog.records` frames are updated only by the 2 s scan. The size source of a parked window is `Engine.lastAppliedFrame` (`Sources/OverflowKit/Engine/EngineSlide.swift:22`).
- `comment-gate.py` cannot run inside the derivation (the nixpkgs swift has no SwiftParser). It is a local gate before a push.
- `tools/xref.py` crashes SourceKit without `--skip Sources/OverflowSelfTests`.
- The diagrams are the SVG files of `docs/diagrams/`, rendered from the Mermaid sources next to them by Pele, the renderer Obsidian uses (`tools/pele.nix`). `python3 tools/diagrams.py --write` renders and `--check` fails when a committed SVG differs from its source or is not shown here. The three state charts are the reachable state spaces of TLA+ models, collapsed to the states a reader needs; TLC (TLA+ tools 1.7.4) checked the rules named under each chart.
- Open items. RB-19 is a race in `WorkspaceSlideProxy.slides` (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:6`), written on main and read from an AX lane thread by `isActive(on:)` (`:18`). It crashes in the 6-way parallel self-test (`Sources/OverflowSelfTests/SelfTestLifecycle.swift:491`). RB-17 is the 2.5 s budget at `SelfTestPanel.swift:671`, which failed once under load. The cause is not known.
