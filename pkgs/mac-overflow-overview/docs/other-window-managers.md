# Other window managers on the same channels

The [design document](design.md) shows this window manager as a client of Apple's window server: the WindowServer and the apps in one band, the Apple APIs it uses in a second one, its own units in a third. This page puts four other window managers, AeroSpace, yabai, rift and yashiki, beside it in the same three bands and compares them API family by API family.

The unit of comparison is the API family: 21 public families and 5 private ones, the same 26 for every project. Every project has exactly one row per family, used or not, so a gap in a diagram is a finding and not an omission. Each project was read at one pinned commit (the [sources table](#sources-versions-and-licenses)). Every used row cites `path:line` in that tree, and `tools/window-managers.py --verify-source` refuses a row whose line is a comment or names none of the row's symbols. The snapshot was taken on 2026-11-29. These projects change, so a row is a snapshot and not a promise. Nothing is copied from them: the page names Apple's identifiers and the projects' own, and links to the commits.

## Five diagrams, one shape

Each diagram is generated from the same table by `tools/window-managers.py --write`: the macOS band is the same for all five, the middle band holds the families the project uses, and the bottom band holds its processes.

<!-- wm-diagram-aerospace -->
![AeroSpace and Apple's window server](diagrams/aerospace-and-macos.svg)

AeroSpace, Swift, read at `4dd2692fea` on 2026-11-28. Every arrow is a row of the table below.
<!-- /wm-diagram-aerospace -->

One server and the `aerospace` CLI over a Unix-domain socket. The server reaches the windows only through Accessibility, plus `_AXUIElementGetWindow` for the window id, which the package's `PrivateApi` target declares and links from the framework that exports it. It has no windows of its own: a bar and borders come from separate projects that it calls through `exec` hooks, and it uses no private window-server function. Accessibility is the only permission; SIP stays on.

<!-- wm-diagram-yabai -->
![yabai and Apple's window server](diagrams/yabai-and-macos.svg)

yabai, C and Objective-C, read at `477e859d26` on 2026-11-24. Every arrow is a row of the table below.
<!-- /wm-diagram-yabai -->

One daemon, the `yabai -m` CLI and the optional scripting addition. The daemon reaches the windows through Accessibility and, for what Accessibility cannot do (create, destroy and reorder Spaces, opacity, shadow, sub-layer, sticky, scratchpad, picture in picture, the window animation), through SkyLight functions that the makefile links into the binary. The calls macOS refuses from the daemon travel through the addition, which is loaded into `Dock.app` and needs SIP partly disabled. Two symbols are resolved by name at run time. Hotkeys are not yabai's: skhd is a separate daemon with its own event tap. Permissions: Accessibility, and Screen Recording for the window animation.

<!-- wm-diagram-rift -->
![rift and Apple's window server](diagrams/rift-and-macos.svg)

rift, Rust, read at `9bfb0581fb` on 2026-11-28. Every arrow is a row of the table below.
<!-- /wm-diagram-rift -->

One daemon, started by a per-user launchd service, and `rift-cli` over Mach messages. rift links SkyLight at build time and declares 58 of its functions: it reads Spaces and window-server state through them and writes through the window management bridge. Accessibility comes through the `objc2` crates. Its own windows (the Mission Control replacement, the covers over parked windows, the drag preview) are windows of the `cgs` crate over SkyLight. It is the only one of the four that moves real windows through intermediate frames, one Accessibility write per `CADisplayLink` tick, and the only one that links the private MultitouchSupport framework, for gestures and haptics. Permissions: Accessibility and Screen Recording; SIP stays on.

<!-- wm-diagram-yashiki -->
![yashiki and Apple's window server](diagrams/yashiki-and-macos.svg)

yashiki, Rust, read at `4dc2f7b63b` on 2026-11-07. Every arrow is a row of the table below.
<!-- /wm-diagram-yashiki -->

One daemon, the `yashiki` CLI and an event stream over Unix-domain sockets, and layout engines as separate executables that answer JSON over stdin and stdout. It declares `_AXUIElementGetWindow` itself and looks three read-only CoreGraphics functions up by name at run time to list the Spaces. Its event tap consumes and dispatches matched keys; a listen-only mouse tap serves auto-raise. Tags are bitmasks and the windows of other tags are parked off-screen. Accessibility is the only permission; SIP stays on.

<!-- wm-diagram-mac-overflow-overview -->
![this repository and Apple's window server](diagrams/mac-overflow-overview-and-macos.svg)

this repository, Swift, read at `716d862bed` on 2026-11-29. Every arrow is a row of the table below.
<!-- /wm-diagram-mac-overflow-overview -->

The daemon, the bar and one CLI over a Unix-domain socket; a broker app holds the Accessibility grant, and its launchd agent is registered outside this repository. Two private symbols, both read-only and resolved by name at run time: `_AXUIElementGetWindow` for the window id and `CGSGetActiveSpace` for the active Space; `tools/apple-api-private.tsv` lists the non-public names the product resolves by name. Pixels come through ScreenCaptureKit for the overview's snapshots, so Screen Recording is the second permission. SIP stays on.

## The 26 families, side by side

A dash means the family is not used. In the public table, `private` means the project reaches that goal through private symbols (the insert-feedback window for yabai, the windows of rift). In the private table, the cell says how each symbol enters the binary; the [next section](#what-each-window-manager-uses) gives the symbols and the lines.

<!-- wm-matrix -->
**Public APIs**

| Family | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | yes | yes | yes | yes | yes |
| Accessibility writes and actions (`ax-write`) | yes | yes | yes | yes | yes |
| Accessibility notifications (`ax-observe`) | yes | yes | yes | yes | yes |
| Accessibility permission (`ax-trust`) | yes | yes | yes | yes | yes |
| The window list (`cg-window-list`) | yes | yes | yes | yes | yes |
| Event tap (`cg-event-tap`) | — | yes | yes | yes | yes |
| Posted events and the pointer (`cg-event-post`) | — | yes | yes | yes | — |
| NSEvent monitors (`nsevent-monitor`) | yes | — | — | — | yes |
| Carbon events and hotkeys (`carbon-events`) | yes | yes | yes | — | — |
| Workspace and screen notifications (`workspace-notes`) | yes | yes | yes | yes | yes |
| Session notifications (`session-notes`) | — | yes | yes | — | yes |
| Display geometry (`display-info`) | yes | yes | yes | yes | yes |
| Running applications (`app-activation`) | yes | yes | yes | yes | yes |
| Display link (`display-link`) | — | yes | yes | — | yes |
| Window pixels (`pixels`) | — | — | — | — | yes |
| Screen Recording permission (`screen-recording`) | — | yes | yes | — | yes |
| Windows of its own (`own-windows`) | yes | private | private | yes | yes |
| Process list (`process-list`) | — | yes | yes | — | yes |
| launchd (`service`) | yes | yes | yes | — | — |
| CLI transport (`ipc`) | yes | yes | yes | yes | yes |
| Starting other programs (`spawn`) | yes | yes | yes | yes | yes |

**Private APIs**

| Family | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Private Accessibility symbols (`ax-private`) | direct | direct | direct | direct | dlsym |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | — | linked | linked | dlsym | dlsym |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | — | linked | linked | — | — |
| Private multitouch and haptics (`multitouch-private`) | — | — | linked | — | — |
| Code inside an Apple process (`injection-host`) | — | addition | — | — | — |
<!-- /wm-matrix -->

## What each window manager uses

One table per project, the same 26 rows in each. `Used by` names the processes that call the family; a process the project only starts (`exec hooks`, `layout engines`) is named in that process row as `started by` the family. `Binding` is how the symbols enter the binary; `Evidence` is `path:line` in the pinned tree (a link for the four external projects).

### AeroSpace

<!-- wm-detail-aerospace -->
| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |
|---|---|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | server | AXUIElementCopyAttributeValue; AXUIElementCreateApplication | role, subrole, frame and title of each window, and the focused window | accessibility | unchanged | declared by the project | [Sources/AppBundle/util/accessibility.swift:349](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/accessibility.swift#L349); [Sources/AppBundle/tree/MacApp.swift:69](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/tree/MacApp.swift#L69) |
| Accessibility writes and actions (`ax-write`) | server | AXUIElementSetAttributeValue; AXUIElementPerformAction | position and size of the managed windows; the buttons of a window | accessibility | unchanged | declared by the project | [Sources/AppBundle/util/accessibility.swift:383](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/accessibility.swift#L383); [Sources/AppBundle/tree/MacApp.swift:121](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/tree/MacApp.swift#L121) |
| Accessibility notifications (`ax-observe`) | server | AXObserverCreate; AXObserverAddNotification | the Accessibility notifications of each app | accessibility | unchanged | declared by the project | [Sources/AppBundle/util/accessibility.swift:404](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/accessibility.swift#L404); [Sources/AppBundle/util/AxSubscription.swift:19](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/AxSubscription.swift#L19) |
| Accessibility permission (`ax-trust`) | server | AXIsProcessTrustedWithOptions | asks for the Accessibility permission once | accessibility | unchanged | declared by the project | [Sources/AppBundle/util/accessibility.swift:10](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/accessibility.swift#L10) |
| The window list (`cg-window-list`) | server | CGWindowListCopyWindowInfo | the window level of each window (the window level cache) | none | unchanged | declared by the project | [Sources/AppBundle/windowLevelCache.swift:25](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/windowLevelCache.swift#L25) |
| Event tap (`cg-event-tap`) | not used | — | — | — | — | — | — |
| Posted events and the pointer (`cg-event-post`) | not used | — | — | — | — | — | — |
| NSEvent monitors (`nsevent-monitor`) | server | addGlobalMonitorForEvents | mouse clicks and moves for focus-follows-mouse and the session refresh | accessibility | unchanged | declared by the project | [Sources/AppBundle/GlobalObserver.swift:56](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/GlobalObserver.swift#L56); [Sources/AppBundle/mouse/focusFollowsMouse.swift:22](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/mouse/focusFollowsMouse.swift#L22) |
| Carbon events and hotkeys (`carbon-events`) | server | HotKey; IsSecureEventInputEnabled | the global hotkeys of the binding modes; the secure input notice | accessibility | unchanged | through a package | [Package.swift:47](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Package.swift#L47); [Sources/AppBundle/ui/SecureInputView.swift:19](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/ui/SecureInputView.swift#L19) |
| Workspace and screen notifications (`workspace-notes`) | server | NSWorkspace.shared.notificationCenter; NSScreen.screens | app launch, termination and activation; the monitor list | none | unchanged | declared by the project | [Sources/AppBundle/GlobalObserver.swift:48](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/GlobalObserver.swift#L48); [Sources/Common/util/commonUtil.swift:36](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/Common/util/commonUtil.swift#L36) |
| Session notifications (`session-notes`) | not used | — | — | — | — | — | — |
| Display geometry (`display-info`) | server | NSScreen.main; NSScreen.screensHaveSeparateSpaces | the monitors and their frames; whether each display has its own Spaces | none | unchanged | declared by the project | [Sources/AppBundle/model/MonitorInfo.swift:110](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/model/MonitorInfo.swift#L110); [Sources/AppBundle/tree/MacApp.swift:150](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/tree/MacApp.swift#L150) |
| Running applications (`app-activation`) | server | NSRunningApplication; frontmostApplication | the frontmost app and the running apps | none | unchanged | declared by the project | [Sources/AppBundle/GlobalObserver.swift:8](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/GlobalObserver.swift#L8); [Sources/AppBundle/getNativeFocusedWindow.swift:14](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/getNativeFocusedWindow.swift#L14) |
| Display link (`display-link`) | not used | — | — | — | — | — | — |
| Window pixels (`pixels`) | not used | — | — | — | — | — | — |
| Screen Recording permission (`screen-recording`) | not used | — | — | — | — | — | — |
| Windows of its own (`own-windows`) | server | NSPanel | the HUD and the volume overlay | none | unchanged | declared by the project | [Sources/AppBundle/ui/NSPanelHud.swift:3](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/ui/NSPanelHud.swift#L3); [Sources/AppBundle/ui/VolumeView.swift:5](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/ui/VolumeView.swift#L5) |
| Process list (`process-list`) | not used | — | — | — | — | — | — |
| launchd (`service`) | server | SMAppService | start at login | none | unchanged | declared by the project | [Sources/AppBundle/config/startAtLogin.swift:8](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/config/startAtLogin.swift#L8) |
| CLI transport (`ipc`) | cli, server | NWListener; NWEndpoint | the CLI over a Unix-domain socket through the Network framework | none | unchanged | declared by the project | [Sources/AppBundle/server.swift:9](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/server.swift#L9); [Sources/Cli/_main.swift:28](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/Cli/_main.swift#L28) |
| Starting other programs (`spawn`) | server | Process | the exec command: a shell command of a binding mode, of a rule or of a hook, run and not waited for | none | unchanged | declared by the project | [Sources/AppBundle/command/impl/ExecAndForgetCommand.swift:11](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/command/impl/ExecAndForgetCommand.swift#L11) |
| Private Accessibility symbols (`ax-private`) | server | _AXUIElementGetWindow | the window id of an Accessibility element | accessibility | unchanged | declared by the project | [Sources/PrivateApi/include/private.h:26](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/PrivateApi/include/private.h#L26); [Sources/AppBundle/util/accessibility.swift:390](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Sources/AppBundle/util/accessibility.swift#L390) |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | not used | — | — | — | — | — | — |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | not used | — | — | — | — | — | — |
| Private multitouch and haptics (`multitouch-private`) | not used | — | — | — | — | — | — |
| Code inside an Apple process (`injection-host`) | not used | — | — | — | — | — | — |
<!-- /wm-detail-aerospace -->

### yabai

<!-- wm-detail-yabai -->
| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |
|---|---|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | daemon | AXUIElementCopyAttributeValue | role, subrole, frame, title and the focused window of each app | accessibility | unchanged | declared by the project | [src/application.c:82](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/application.c#L82) |
| Accessibility writes and actions (`ax-write`) | daemon | AXUIElementSetAttributeValue; AXUIElementPerformAction; AXUIElementSetMessagingTimeout | position, size and focus of a window; its buttons | accessibility | unchanged | declared by the project | [src/window_manager.c:155](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L155); [src/window_manager.c:1336](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L1336); [src/window_manager.c:2719](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L2719) |
| Accessibility notifications (`ax-observe`) | daemon | AXObserverCreate; AXObserverAddNotification | the Accessibility notifications of each app | accessibility | unchanged | declared by the project | [src/application.c:45](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/application.c#L45); [src/application.c:47](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/application.c#L47) |
| Accessibility permission (`ax-trust`) | daemon | AXIsProcessTrustedWithOptions | asks for the Accessibility permission | accessibility | unchanged | declared by the project | [src/misc/helpers.h:494](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/misc/helpers.h#L494) |
| The window list (`cg-window-list`) | daemon | CGWindowListCopyWindowInfo | the window list on each pass of the event loop | none | unchanged | declared by the project | [src/event_loop.c:1504](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/event_loop.c#L1504) |
| Event tap (`cg-event-tap`) | daemon | CGEventTapCreate | mouse events for the mouse modifier actions | accessibility | unchanged | declared by the project | [src/mouse_handler.c:278](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/mouse_handler.c#L278) |
| Posted events and the pointer (`cg-event-post`) | daemon | CGEventPost; CGWarpMouseCursorPosition | keys that drive Mission Control; the pointer moved to the focused window | accessibility | unchanged | declared by the project | [src/space_manager.c:971](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/space_manager.c#L971); [src/space_manager.c:946](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/space_manager.c#L946) |
| NSEvent monitors (`nsevent-monitor`) | not used | — | — | — | — | — | — |
| Carbon events and hotkeys (`carbon-events`) | daemon | InstallEventHandler; GetApplicationEventTarget | app launch and quit events | none | unchanged | declared by the project | [src/process_manager.c:232](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/process_manager.c#L232); [src/process_manager.c:251](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/process_manager.c#L251) |
| Workspace and screen notifications (`workspace-notes`) | daemon | NSWorkspaceDidHideApplicationNotification; NSWorkspaceWillSleepNotification; NSScreen | app hidden and shown, wake, the screen list | none | unchanged | declared by the project | [src/workspace.m:169](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/workspace.m#L169); [src/workspace.m:130](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/workspace.m#L130) |
| Session notifications (`session-notes`) | daemon | NSDistributedNotificationCenter | sleep and wake through distributed notifications | none | unchanged | declared by the project | [src/workspace.m:182](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/workspace.m#L182) |
| Display geometry (`display-info`) | daemon | CGGetActiveDisplayList; CGDisplayBounds | the displays and their bounds | none | unchanged | declared by the project | [src/display_manager.c:394](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/display_manager.c#L394); [src/display.c:125](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/display.c#L125) |
| Running applications (`app-activation`) | daemon | NSRunningApplication | the running applications | none | unchanged | declared by the project | [src/workspace.m:30](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/workspace.m#L30) |
| Display link (`display-link`) | daemon | CVDisplayLink | the frame animation of a window list | none | partly disabled | declared by the project | [src/window_manager.c:539](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L539) |
| Window pixels (`pixels`) | not used | — | the capture goes through SLSHWCaptureWindowList, listed under sls-private | — | — | — | — |
| Screen Recording permission (`screen-recording`) | daemon | CGPreflightScreenCaptureAccess; CGRequestScreenCaptureAccess | the window animation | screen-recording | partly disabled | declared by the project | [src/message.c:1306](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/message.c#L1306); [src/message.c:1310](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/message.c#L1310) |
| Windows of its own (`own-windows`) | daemon | SLSNewWindowWithOpaqueShapeAndContext; CGSNewRegionWithRect | the insert feedback indicator | none | partly disabled | private framework linked | [src/view.c:12](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/view.c#L12); [src/view.c:18](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/view.c#L18) |
| Process list (`process-list`) | daemon | sysctl; kinfo_proc | the process list behind the windows | none | unchanged | declared by the project | [src/process_manager.c:72](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/process_manager.c#L72); [src/process_manager.c:78](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/process_manager.c#L78) |
| launchd (`service`) | daemon | LaunchAgent; launchd | the service the CLI installs | none | unchanged | declared by the project | [src/misc/service.h:6](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/misc/service.h#L6); [src/yabai.c:190](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/yabai.c#L190) |
| CLI transport (`ipc`) | cli, daemon | AF_UNIX; sockaddr_un | the CLI over Unix-domain sockets | none | unchanged | declared by the project | [src/message.c:3018](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/message.c#L3018); [src/message.c:3019](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/message.c#L3019) |
| Starting other programs (`spawn`) | daemon | fork; execvp | the action of a signal, run by a forked child | none | unchanged | declared by the project | [src/event_signal.c:64](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/event_signal.c#L64); [src/event_signal.c:92](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/event_signal.c#L92) |
| Private Accessibility symbols (`ax-private`) | daemon | _AXUIElementGetWindow; _AXUIElementCreateWithRemoteToken | the window id of an Accessibility element; an element from a token the addition sends | accessibility | unchanged | declared by the project | [src/misc/helpers.h:502](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/misc/helpers.h#L502); [src/window_manager.c:1687](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L1687) |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | daemon | CGSGetConnectionPortById; CGSNewRegionWithRect | the window server connection; the region of the insert feedback | none | unchanged | private framework linked | [src/window.c:946](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window.c#L946); [src/view.c:12](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/view.c#L12) |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | daemon, sa | SLSMainConnectionID; SLSCopyManagedDisplaySpaces; SLSSetWindowLevel; SLSPerformAsynchronousBridgedWindowManagementOperation; SLSMoveWindowsToManagedSpace; SLSHWCaptureWindowList | Spaces, window levels, opacity, shadow, focus, the window animation, window capture; 80 declarations in src/misc/extern.h | none | either | private framework linked | [src/yabai.c:144](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/yabai.c#L144); [src/display.c:197](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/display.c#L197); [src/window_manager.c:479](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L479); [src/space_manager.c:667](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/space_manager.c#L667); [src/osax/payload.m:60](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/osax/payload.m#L60); [src/window_manager.c:523](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/window_manager.c#L523); [src/yabai.c:149](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/yabai.c#L149) |
| Private multitouch and haptics (`multitouch-private`) | not used | — | — | — | — | — | — |
| Code inside an Apple process (`injection-host`) | sa | /Library/ScriptingAdditions/yabai.osax; Dock.app | the scripting addition is loaded into Dock.app and carries the elevated calls | none | partly disabled | loaded into an Apple process | [src/sa.m:80](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/sa.m#L80); [src/sa.m:296](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/sa.m#L296) |
<!-- /wm-detail-yabai -->

### rift

<!-- wm-detail-rift -->
| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |
|---|---|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | daemon | AXUIElementCreateApplication; AXUIElementCopyAttributeValue | role, subrole, frame and title of each window | accessibility | unchanged | through a crate | [src/sys/axuielement.rs:74](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs#L74); [src/sys/axuielement.rs:143](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs#L143) |
| Accessibility writes and actions (`ax-write`) | daemon | AXUIElementSetAttributeValue; AXUIElementPerformAction | position, size and raise, one write per animation tick | accessibility | unchanged | through a crate | [src/sys/axuielement.rs:345](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs#L345); [src/sys/axuielement.rs:334](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs#L334) |
| Accessibility notifications (`ax-observe`) | daemon | AXObserverCreate; AXObserverAddNotification | the Accessibility notifications of each app | accessibility | unchanged | through a crate | [src/sys/observer.rs:54](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/observer.rs#L54) |
| Accessibility permission (`ax-trust`) | daemon | AXIsProcessTrustedWithOptions | asks for the Accessibility permission | accessibility | unchanged | declared by the project | [src/sys/accessibility.rs:12](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/accessibility.rs#L12) |
| The window list (`cg-window-list`) | daemon | CGWindowListCopyWindowInfo | the window list as the window server sees it | none | unchanged | declared by the project | [src/sys/window_server.rs:18](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/window_server.rs#L18) |
| Event tap (`cg-event-tap`) | daemon | CGEventTapProxy; CGEventTapLocation; CGEventTapOptions | a hand-written event tap (src/sys/event_tap.rs) for keys and mouse events | accessibility | unchanged | declared by the project | [src/sys/event_tap.rs:7](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/event_tap.rs#L7) |
| Posted events and the pointer (`cg-event-post`) | daemon | CGEventPost; CGWarpMouseCursorPosition; CGAssociateMouseAndMouseCursorPosition | events posted on a Space switch; the pointer warped and re-associated | accessibility | unchanged | declared by the project | [src/sys/skylight.rs:332](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/skylight.rs#L332); [src/sys/event.rs:69](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/event.rs#L69) |
| NSEvent monitors (`nsevent-monitor`) | not used | — | — | — | — | — | — |
| Carbon events and hotkeys (`carbon-events`) | daemon | InstallEventHandler; TISCopyCurrentASCIICapableKeyboardLayoutInputSource | app launch and quit events; the keyboard layout behind a hotkey | none | unchanged | declared by the project | [src/sys/carbon.rs:225](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/carbon.rs#L225); [src/sys/hotkey.rs:1199](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/hotkey.rs#L1199) |
| Workspace and screen notifications (`workspace-notes`) | daemon | NSWorkspaceDidActivateApplicationNotification; NSWorkspaceWillSleepNotification; NSApplicationDidChangeScreenParametersNotification | app activation, sleep and wake, screen changes | none | unchanged | through a crate | [src/actor/notification_center.rs:373](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/actor/notification_center.rs#L373); [src/actor/notification_center.rs:367](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/actor/notification_center.rs#L367) |
| Session notifications (`session-notes`) | daemon | NSDistributedNotificationCenter; com.apple.screenIsLocked | screen lock and unlock through distributed notifications | none | unchanged | through a crate | [src/actor/notification_center.rs:429](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/actor/notification_center.rs#L429) |
| Display geometry (`display-info`) | daemon | CGGetActiveDisplayList; CGDisplayBounds | the displays and their bounds | none | unchanged | declared by the project | [src/sys/screen.rs:516](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/screen.rs#L516) |
| Running applications (`app-activation`) | daemon | NSRunningApplication | the running applications | none | unchanged | through a crate | [src/ui/mission_control.rs:11](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/mission_control.rs#L11) |
| Display link (`display-link`) | daemon | CADisplayLink | the clock of the window animation | none | unchanged | through a crate | [src/sys/display_link.rs:15](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/display_link.rs#L15) |
| Window pixels (`pixels`) | not used | — | the window images come through SLSHWCaptureWindowList, listed under sls-private | — | — | — | — |
| Screen Recording permission (`screen-recording`) | daemon | CGPreflightScreenCaptureAccess; CGRequestScreenCaptureAccess | the Mission Control replacement | screen-recording | unchanged | through a crate | [src/ui/mission_control.rs:1430](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/mission_control.rs#L1430); [src/ui/settings/interface.rs:271](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/settings/interface.rs#L271) |
| Windows of its own (`own-windows`) | daemon | CgsWindow; WindowSurface; NSWindow | the Mission Control replacement, the covers over parked windows and the drag preview, as windows of the cgs crate over SkyLight; the settings window (AppKit) | none | unchanged | through a crate | [src/ui/mission_control.rs:672](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/mission_control.rs#L672); [src/actor/reactor/parking_occluders.rs:116](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/actor/reactor/parking_occluders.rs#L116); [src/ui/settings/process.rs:226](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/settings/process.rs#L226) |
| Process list (`process-list`) | daemon | sysctl | the process behind a window, in the settings window | none | unchanged | declared by the project | [src/ui/settings/process.rs:140](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ui/settings/process.rs#L140) |
| launchd (`service`) | daemon | launchctl; LaunchAgent | the per-user service | none | unchanged | declared by the project | [src/sys/service.rs:217](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/service.rs#L217); [src/sys/service.rs:334](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/service.rs#L334) |
| CLI transport (`ipc`) | cli, daemon | mach_port_ | the CLI over Mach messages | none | unchanged | declared by the project | [crates/rift-client/src/lib.rs:477](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/crates/rift-client/src/lib.rs#L477) |
| Starting other programs (`spawn`) | daemon | std::process::Command; posix_spawnp | the exec key binding; the CLI subscription, for which the daemon spawns rift-cli | none | unchanged | declared by the project | [src/common/util.rs:77](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/common/util.rs#L77); [src/ipc/cli_exec.rs:269](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/ipc/cli_exec.rs#L269) |
| Private Accessibility symbols (`ax-private`) | daemon | _AXUIElementGetWindow; _AXUIElementCreateWithRemoteToken | the window id of an Accessibility element | accessibility | unchanged | declared by the project | [src/sys/window_server.rs:79](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/window_server.rs#L79); [src/sys/axuielement.rs:17](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs#L17) |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | daemon | CGSGetActiveSpace; CGSCopyManagedDisplaySpaces; CGSEventType | the active Space and the Spaces of each display; the event type in the tap callback | none | unchanged | private framework linked | [src/sys/window_server.rs:965](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/window_server.rs#L965); [src/sys/screen.rs:752](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/screen.rs#L752) |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | daemon | SLSMainConnectionID; SLSWindowManagementBridgeSetDelegate; SLPSPostEventRecordTo; SLSFindWindowAndOwner | the window query, Spaces, the window management bridge, focus; 58 declarations in src/sys/skylight.rs | none | unchanged | private framework linked | [src/sys/skylight.rs:370](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/skylight.rs#L370); [src/sys/skylight.rs:382](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/skylight.rs#L382) |
| Private multitouch and haptics (`multitouch-private`) | daemon | MultitouchSupport; FeedbackPattern | trackpad gestures and haptics (the multitouch crate over the MultitouchSupport framework) | none | unchanged | private framework linked | [build.rs:54](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/build.rs#L54); [src/sys/haptics.rs:3](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/haptics.rs#L3) |
| Code inside an Apple process (`injection-host`) | not used | — | — | — | — | — | — |
<!-- /wm-detail-rift -->

### yashiki

<!-- wm-detail-yashiki -->
| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |
|---|---|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | daemon | AXUIElementCopyAttributeValue; AXUIElementGetPid | role, subrole, frame and title of each window | accessibility | unchanged | declared by the project | [yashiki/src/macos/accessibility.rs:47](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L47); [yashiki/src/macos/accessibility.rs:57](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L57) |
| Accessibility writes and actions (`ax-write`) | daemon | AXUIElementSetAttributeValue; AXUIElementPerformAction | position and size of a window; raise | accessibility | unchanged | declared by the project | [yashiki/src/macos/accessibility.rs:52](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L52); [yashiki/src/macos/accessibility.rs:58](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L58) |
| Accessibility notifications (`ax-observe`) | daemon | AXObserverCreate; AXObserverAddNotification | the Accessibility notifications of each app | accessibility | unchanged | declared by the project | [yashiki/src/macos/accessibility.rs:62](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L62); [yashiki/src/macos/accessibility.rs:67](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L67) |
| Accessibility permission (`ax-trust`) | daemon | AXIsProcessTrustedWithOptions | asks for the Accessibility permission | accessibility | unchanged | declared by the project | [yashiki/src/macos/accessibility.rs:44](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L44) |
| The window list (`cg-window-list`) | daemon | CGWindowListCopyWindowInfo | the windows of a display | none | unchanged | declared by the project | [yashiki/src/macos/display.rs:143](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/display.rs#L143) |
| Event tap (`cg-event-tap`) | daemon | CGEventTap | the hotkeys, and a listen-only tap for auto-raise | accessibility | unchanged | through a crate | [yashiki/src/macos/hotkey.rs:233](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/hotkey.rs#L233) |
| Posted events and the pointer (`cg-event-post`) | daemon | CGWarpMouseCursorPosition | the pointer moved | accessibility | unchanged | through a crate | [yashiki/src/platform.rs:651](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/platform.rs#L651) |
| NSEvent monitors (`nsevent-monitor`) | not used | — | — | — | — | — | — |
| Carbon events and hotkeys (`carbon-events`) | not used | — | — | — | — | — | — |
| Workspace and screen notifications (`workspace-notes`) | daemon | NSWorkspaceDidLaunchApplicationNotification; NSApplicationDidChangeScreenParametersNotification | app launch, termination and activation; screen changes | none | unchanged | through a crate | [yashiki/src/macos/workspace.rs:224](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/workspace.rs#L224); [yashiki/src/macos/workspace.rs:269](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/workspace.rs#L269) |
| Session notifications (`session-notes`) | not used | — | — | — | — | — | — |
| Display geometry (`display-info`) | daemon | CGGetActiveDisplayList; CGDisplayBounds; NSScreen | the displays and their bounds | none | unchanged | declared by the project | [yashiki/src/macos/display.rs:291](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/display.rs#L291); [yashiki/src/macos/display.rs:310](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/display.rs#L310) |
| Running applications (`app-activation`) | daemon | NSRunningApplication | the running applications | none | unchanged | through a crate | [yashiki/src/macos/workspace.rs:13](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/workspace.rs#L13) |
| Display link (`display-link`) | not used | — | — | — | — | — | — |
| Window pixels (`pixels`) | not used | — | — | — | — | — | — |
| Screen Recording permission (`screen-recording`) | not used | — | — | — | — | — | — |
| Windows of its own (`own-windows`) | daemon | NSStatusItem | a menu bar item that names the tags | none | unchanged | through a crate | [yashiki/src/app.rs:167](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/app.rs#L167) |
| Process list (`process-list`) | not used | — | — | — | — | — | — |
| launchd (`service`) | not used | — | none documented | — | — | — | — |
| CLI transport (`ipc`) | cli, daemon | UnixListener; UnixStream | the CLI and the event stream over Unix-domain sockets | none | unchanged | declared by the project | [yashiki/src/ipc/server.rs:29](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/ipc/server.rs#L29); [yashiki/src/ipc/client.rs:12](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/ipc/client.rs#L12) |
| Starting other programs (`spawn`) | daemon | std::process::Command | the layout engines over stdin and stdout, the init script, and rule commands through /bin/bash | none | unchanged | declared by the project | [yashiki/src/layout.rs:57](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/layout.rs#L57); [yashiki/src/app.rs:1589](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/app.rs#L1589) |
| Private Accessibility symbols (`ax-private`) | daemon | _AXUIElementGetWindow | the window id of an Accessibility element | accessibility | unchanged | declared by the project | [yashiki/src/macos/accessibility.rs:81](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs#L81) |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | daemon | CGSMainConnectionID; CGSCopySpacesForWindows; CGSCopyManagedDisplaySpaces | the Spaces of each display and of each window, looked up by name at run time | none | unchanged | resolved by name at run time | [yashiki/src/macos/space.rs:26](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/space.rs#L26) |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | not used | — | — | — | — | — | — |
| Private multitouch and haptics (`multitouch-private`) | not used | — | — | — | — | — | — |
| Code inside an Apple process (`injection-host`) | not used | — | — | — | — | — | — |
<!-- /wm-detail-yashiki -->

### This repository

<!-- wm-detail-mac-overflow-overview -->
| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |
|---|---|---|---|---|---|---|---|
| Accessibility reads (`ax-read`) | daemon | AXUIElementCopyAttributeValue | role, subrole, frame, title and the focused window of each app | accessibility | unchanged | declared by the project | `Sources/OverflowKit/Windows/AXKernel.swift:223` |
| Accessibility writes and actions (`ax-write`) | daemon | AXUIElementSetAttributeValue; AXUIElementPerformAction; AXUIElementSetMessagingTimeout | position and size on a lane per pid with a 20 ms timeout; raise before a focus write; the close button | accessibility | unchanged | declared by the project | `Sources/OverflowKit/Windows/AXKernel.swift:480`; `Sources/OverflowKit/Windows/AXKernel.swift:208`; `Sources/OverflowKit/Engine/EngineFocus.swift:599`; `Sources/OverflowKit/Support/InteractionLatencyPolicy.swift:9` |
| Accessibility notifications (`ax-observe`) | daemon | AXObserverCreate; AXObserverAddNotification | the Accessibility notifications of each app and of the system-wide element | accessibility | unchanged | declared by the project | `Sources/OverflowKit/Windows/WindowObserver.swift:192`; `Sources/OverflowKit/Windows/WindowObserver.swift:195` |
| Accessibility permission (`ax-trust`) | daemon | AXIsProcessTrustedWithOptions | asks for the Accessibility permission once | accessibility | unchanged | declared by the project | `Sources/OverflowKit/Windows/AXKernel.swift:216` |
| The window list (`cg-window-list`) | daemon, bar | CGWindowListCopyWindowInfo | the frame, owner and layer of one window when a change arrives or a window appears; the on-screen list behind the catalog; the bar's panels | none | unchanged | declared by the project | `Sources/OverflowKit/Windows/AXKernel.swift:312`; `Sources/OverflowKit/Windows/AXKernel.swift:407`; `Sources/OverflowKit/Bar/StatusBar.swift:356` |
| Event tap (`cg-event-tap`) | daemon | CGEvent.tapCreate | keys, the wheel and drags | accessibility | unchanged | declared by the project | `Sources/OverflowKit/UI/InputController.swift:179` |
| Posted events and the pointer (`cg-event-post`) | not used | — | tools/boundary-inventory.py lists the symbols; no source calls them | — | — | — | — |
| NSEvent monitors (`nsevent-monitor`) | bar | addGlobalMonitorForEvents; addLocalMonitorForEvents | the bar dismisses its popups on a click outside; the wallpaper plugin watches the same clicks | accessibility | unchanged | declared by the project | `Sources/OverflowKit/Bar/StatusBar.swift:496`; `Sources/OverflowKit/Bar/StatusBar.swift:499`; `plugins/Wallpaper/WallpaperPanel.swift:141` |
| Carbon events and hotkeys (`carbon-events`) | not used | — | — | — | — | — | — |
| Workspace and screen notifications (`workspace-notes`) | daemon | NSWorkspace.shared.notificationCenter; NSWorkspace.didActivateApplicationNotification; NSScreen | app activation, launch and termination, screen parameters | none | unchanged | declared by the project | `Sources/OverflowKit/UI/InputController.swift:208`; `Sources/OverflowKit/Model/MonitorInfo.swift:45` |
| Session notifications (`session-notes`) | daemon | CGSessionCopyCurrentDictionary | the lock state of the session | none | unchanged | declared by the project | `Sources/OverflowKit/Spaces/SessionSight.swift:20` |
| Display geometry (`display-info`) | daemon | NSScreen.screens | the monitors and their frames | none | unchanged | declared by the project | `Sources/OverflowKit/Model/MonitorInfo.swift:45`; `Sources/OverflowKit/Model/MonitorInfo.swift:55` |
| Running applications (`app-activation`) | daemon | NSRunningApplication; frontmostApplication | the frontmost app and the running apps | none | unchanged | declared by the project | `Sources/OverflowKit/UI/InputController.swift:334`; `Sources/OverflowKit/UI/InputController.swift:213` |
| Display link (`display-link`) | daemon | CADisplayLink | the interpolation ticks of the animator, with a timer as the fallback | none | unchanged | declared by the project | `Sources/OverflowKit/Engine/Animator.swift:14` |
| Window pixels (`pixels`) | daemon | SCStream | the snapshots of the slide cover and the thumbnails of the overview | screen-recording | unchanged | declared by the project | `Sources/OverflowKit/Windows/Capture.swift:10` |
| Screen Recording permission (`screen-recording`) | daemon | CGPreflightScreenCaptureAccess; CGRequestScreenCaptureAccess | the overview | screen-recording | unchanged | declared by the project | `Sources/OverflowKit/Windows/Capture.swift:41`; `Sources/OverflowKit/Windows/Capture.swift:45` |
| Windows of its own (`own-windows`) | daemon, bar | NSPanel | the slide cover, the overview, the active border, the side panel button and the bar | none | unchanged | declared by the project | `Sources/OverflowKit/UI/Overlay.swift:1006`; `Sources/OverflowKit/Bar/StatusBar.swift:21` |
| Process list (`process-list`) | daemon, bar | proc_pidinfo; sysctl; kinfo_proc | the agent processes behind the cards; the native Space session | none | unchanged | declared by the project | `plugins/AgentMonitor/AgentMonitor.swift:692`; `Sources/OverflowKit/Spaces/NativeSpaceSession.swift:28` |
| launchd (`service`) | not used | — | the broker's launchd agent is registered outside the repository; the README's enabling section describes the step, and no source or nix file in the tree names launchd | — | — | — | — |
| CLI transport (`ipc`) | cli, daemon | AF_UNIX; sockaddr_un | the CLI over a Unix-domain socket | none | unchanged | declared by the project | `Sources/OverflowKit/Support/Ipc.swift:107` |
| Starting other programs (`spawn`) | bar, daemon | Process | the DNS item runs networksetup; the side panel button runs open | none | unchanged | declared by the project | `Sources/OverflowKit/Bar/BarDns.swift:85`; `Sources/OverflowKit/Engine/EnginePanel.swift:334` |
| Private Accessibility symbols (`ax-private`) | daemon | _AXUIElementGetWindow | the window id of an Accessibility element | accessibility | unchanged | resolved by name at run time | `Sources/OverflowKit/Windows/AXKernel.swift:171` |
| Private CoreGraphics symbols (CGS) (`cgs-private`) | daemon | CGSGetActiveSpace | the active Space, read only | none | unchanged | resolved by name at run time | `Sources/OverflowKit/Spaces/SpaceSight.swift:26` |
| Private SkyLight symbols (SLS, SLPS) (`sls-private`) | not used | — | — | — | — | — | — |
| Private multitouch and haptics (`multitouch-private`) | not used | — | — | — | — | — | — |
| Code inside an Apple process (`injection-host`) | not used | — | — | — | — | — | — |
<!-- /wm-detail-mac-overflow-overview -->

## How the private APIs are handled

A private symbol enters a binary in one of four ways. The project declares it itself and the linker finds it in the framework that exports it (`_AXUIElementGetWindow` lives in the ApplicationServices binary that every process already loads). The build links the private framework (`SkyLight.framework` lives under `/System/Library/PrivateFrameworks`), which the makefile does for yabai and `build.rs` for rift. The binary looks the symbol up by name at run time (`dlsym`, `macho_find_symbol`), which this repository and yashiki do for the CoreGraphics functions. Or the call is made from code loaded into an Apple process, which only yabai's scripting addition does, and which is the only way that needs SIP changed.

What follows from the choice: a linked private framework can disappear from a macOS release without a compile error, but the binary fails to launch; a symbol looked up by name fails at the call and can be logged and skipped; a declared symbol fails at launch as well. yabai and rift write through private functions (Spaces, window levels, the window management bridge, windows of their own); this repository and yashiki only read. rift additionally links a private framework for input devices (MultitouchSupport).

<!-- wm-private -->
| Project | Family | Symbols | Binding | SIP | Used by | Note |
|---|---|---|---|---|---|---|
| AeroSpace | Private Accessibility symbols (`ax-private`) | _AXUIElementGetWindow | declared by the project | unchanged | server | declared in the PrivateApi target of the package |
| yabai | Windows of its own (`own-windows`) | SLSNewWindowWithOpaqueShapeAndContext; CGSNewRegionWithRect | private framework linked | partly disabled | daemon | SkyLight linked by the makefile |
| yabai | Private Accessibility symbols (`ax-private`) | _AXUIElementGetWindow; _AXUIElementCreateWithRemoteToken | declared by the project | unchanged | daemon | declared in src/misc/extern.h |
| yabai | Private CoreGraphics symbols (CGS) (`cgs-private`) | CGSGetConnectionPortById; CGSNewRegionWithRect | private framework linked | unchanged | daemon | SkyLight linked by the makefile |
| yabai | Private SkyLight symbols (SLS, SLPS) (`sls-private`) | SLSMainConnectionID; SLSCopyManagedDisplaySpaces; SLSSetWindowLevel; SLSPerformAsynchronousBridgedWindowManagementOperation; SLSMoveWindowsToManagedSpace; SLSHWCaptureWindowList | private framework linked | either | daemon, sa | SkyLight linked by the makefile, two symbols resolved by name at run time with macho_find_symbol; the calls the daemon may not make itself travel through the addition; the manual lists them per command |
| yabai | Code inside an Apple process (`injection-host`) | /Library/ScriptingAdditions/yabai.osax; Dock.app | loaded into an Apple process | partly disabled | sa | loading needs SIP partly disabled |
| rift | Windows of its own (`own-windows`) | CgsWindow; WindowSurface; NSWindow | through a crate | unchanged | daemon | — |
| rift | Private Accessibility symbols (`ax-private`) | _AXUIElementGetWindow; _AXUIElementCreateWithRemoteToken | declared by the project | unchanged | daemon | declared in src/sys/skylight.rs |
| rift | Private CoreGraphics symbols (CGS) (`cgs-private`) | CGSGetActiveSpace; CGSCopyManagedDisplaySpaces; CGSEventType | private framework linked | unchanged | daemon | SkyLight linked by build.rs |
| rift | Private SkyLight symbols (SLS, SLPS) (`sls-private`) | SLSMainConnectionID; SLSWindowManagementBridgeSetDelegate; SLPSPostEventRecordTo; SLSFindWindowAndOwner | private framework linked | unchanged | daemon | SkyLight linked by build.rs |
| rift | Private multitouch and haptics (`multitouch-private`) | MultitouchSupport; FeedbackPattern | private framework linked | unchanged | daemon | the framework linked by build.rs |
| yashiki | Private Accessibility symbols (`ax-private`) | _AXUIElementGetWindow | declared by the project | unchanged | daemon | — |
| yashiki | Private CoreGraphics symbols (CGS) (`cgs-private`) | CGSMainConnectionID; CGSCopySpacesForWindows; CGSCopyManagedDisplaySpaces | resolved by name at run time | unchanged | daemon | resolved by name at run time |
| this repository | Private Accessibility symbols (`ax-private`) | _AXUIElementGetWindow | resolved by name at run time | unchanged | daemon | resolved by name with dlsym |
| this repository | Private CoreGraphics symbols (CGS) (`cgs-private`) | CGSGetActiveSpace | resolved by name at run time | unchanged | daemon | resolved by name at run time |
<!-- /wm-private -->

## Beyond the APIs

The channels:

| | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Language and processes | Swift; one server and the `aerospace` CLI | C; one daemon, the `yabai -m` CLI and the optional addition | Rust; one daemon started by a per-user launchd service, and the `rift-cli` | Rust; one daemon, the `yashiki` CLI over a unix socket, and layout engines as separate executables; configured by an executable `~/.config/yashiki/init` of CLI commands | Swift; the daemon, the bar and one CLI |
| SIP | unchanged | unchanged for the Accessibility path; the addition needs SIP partly disabled | unchanged | unchanged | unchanged |
| macOS Spaces | ignored; windows are parked off-screen and one Space per display is recommended | a Space is a workspace; focusing a Space and moving a window to another Space work with SIP on (since 7.1.19 and 7.1.25); creating and removing Spaces needs the addition | workspaces are virtual; tiling is switched on per Space (`Alt + Z`) | tags are bitmasks, not Spaces; the windows of other tags are parked off-screen and a tag switch is instant | each display and Space has its own workspaces, and a Space change swaps the groups (`Sources/OverflowKit/Engine/EngineSpace.swift:50`) |
| Permissions | Accessibility for `AeroSpace.app` | Accessibility for yabai and for skhd; `sudo` to install the addition | Accessibility | Accessibility; macOS 12 or later | Accessibility, granted to the broker app; Screen Recording for the overview; Automation for the wallpaper |

The behaviour:

| | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Layout | a tree of tiles and accordion containers | `bsp`, `stack` and `float` | traditional, bsp, master-stack, stack and scrolling | `tatami` (master and stack) and `byobu` (accordion), external engines speaking JSON over stdin and stdout; the outer gap comes from the daemon and the inner gap from the layout; `float` and `ignore` rules | columns laid out sideways with a viewport; maximize, zen and floating |
| Motion | none | the optional window animation of a window list (`window_animation_duration`), through the addition | windows glide through intermediate frames; `animate` and `animation_fps` (documented default 100) configure it | none | a cover of snapshots hides the real move of a switch (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift`); the longest animation is 100 ms (`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift`); off by default |
| Input | its own hotkeys, with binding modes | skhd, a separate daemon whose event tap sits at the head of the event stream; a mouse modifier moves, resizes and swaps | its own keymap, configured in `[keys]` | its own event tap: a matched key is consumed and dispatched; a listen-only mouse-movement tap when auto-raise is on (`yashiki/src/macos/hotkey.rs`) | one event tap of the daemon (`Sources/OverflowKit/UI/InputController.swift:179`); Option is the mouse chord modifier |
| Own windows | none; SketchyBar and JankyBorders are separate projects | the insert-feedback indicator, a private window-server window | the Mission Control replacement, the covers over parked windows and the drag preview, through the `cgs` crate | a menu bar item that names the tags | slide cover, overview, active border, side panel button and bar, all `NSPanel`s |

## Sources, versions and licenses

<!-- wm-sources -->
| Project | Language | Repository | Commit | Date | License | License file |
|---|---|---|---|---|---|---|
| AeroSpace | Swift | [github.com/nikitabobko/AeroSpace](https://github.com/nikitabobko/AeroSpace) | `4dd2692fea12aa2d44500aa63c3ef9397ab854d5` | 2026-11-28 | MIT | `LICENSE.txt` |
| yabai | C and Objective-C | [github.com/asmvik/yabai](https://github.com/asmvik/yabai) | `477e859d26dd4489095c55057692abfe809e7502` | 2026-11-24 | MIT | `LICENSE.txt` |
| rift | Rust | [github.com/acsandmann/rift](https://github.com/acsandmann/rift) | `9bfb0581fb42e0287e2857c0ba2eef26f6070a89` | 2026-11-28 | Apache-2.0, with portions from glide-wm | `LICENSE` |
| yashiki | Rust | [github.com/typester/yashiki](https://github.com/typester/yashiki) | `4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1` | 2026-11-07 | MIT | `LICENSE` |
| this repository | Swift | this repository | `716d862bed28e1fbfe3a3288e1b078ab21781856` | 2026-11-29 | none declared (no license file) | `-` |
<!-- /wm-sources -->

The four projects are MIT (AeroSpace, yabai, yashiki) and Apache-2.0 with portions from glide-wm (rift). This page quotes no code and no text from them, so the licenses impose nothing on it; the file links below point at the pinned commits. Documentation pages (guides, wikis, the manual) cannot be pinned and were read on the snapshot date.

- AeroSpace: the [guide](https://nikitabobko.github.io/AeroSpace/guide) (workspaces, Spaces, binding modes, `exec`), [`Package.swift`](https://github.com/nikitabobko/AeroSpace/blob/4dd2692fea12aa2d44500aa63c3ef9397ab854d5/Package.swift) (the `PrivateApi` target), [discussion 1360](https://github.com/nikitabobko/AeroSpace/discussions/1360) (the frame write through `Ax.sizeAttr` and `Ax.topLeftCornerAttr`).
- yabai: the [README](https://github.com/asmvik/yabai) and [`doc/yabai.asciidoc`](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/doc/yabai.asciidoc) (the addition at `/Library/ScriptingAdditions/yabai.osax` and the commands that need it), [`src/yabai.c`](https://github.com/asmvik/yabai/blob/477e859d26dd4489095c55057692abfe809e7502/src/yabai.c) (the sockets `/tmp/yabai_${USER}.socket` and `/tmp/yabai-sa_${USER}.socket`), the [SIP wiki page](https://github.com/asmvik/yabai/wiki/Disabling-System-Integrity-Protection/0b75fef379c579096b2a51d6a0ddeb92ebe12130), the [`CHANGELOG.md`](https://github.com/asmvik/yabai/blob/master/CHANGELOG.md) (7.1.19 and 7.1.25); [skhd](https://github.com/asmvik/skhd) and its [`src/event_tap.c`](https://github.com/asmvik/skhd/blob/master/src/event_tap.c).
- rift: [`src/sys/skylight.rs`](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/skylight.rs), [`src/sys/axuielement.rs`](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/axuielement.rs), [`src/sys/hotkey.rs`](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/sys/hotkey.rs), [`src/actor/reactor/animation.rs`](https://github.com/acsandmann/rift/blob/9bfb0581fb42e0287e2857c0ba2eef26f6070a89/src/actor/reactor/animation.rs), the wiki's [CLI page](https://github.com/acsandmann/rift/wiki/CLI), [workspaces and displays](https://acsandmann.github.io/rift-docs/guides/workspaces/), the configuration reference ([general](https://acsandmann.github.io/rift-docs/reference/configuration/general/), [layouts](https://acsandmann.github.io/rift-docs/reference/configuration/layouts/)).
- yashiki: the [README](https://github.com/typester/yashiki) (install, tags, rules, layouts, commands), [`yashiki/src/macos/accessibility.rs`](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/accessibility.rs), [`hotkey.rs`](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/hotkey.rs), [`space.rs`](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/macos/space.rs), [`src/ipc/server.rs`](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/yashiki/src/ipc/server.rs) (the sockets), the [quick start](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/docs/quick-start.md), the [layout engine protocol](https://github.com/typester/yashiki/blob/4dc2f7b63b1ddc62ee9c35b61a5cfc003eea0ad1/docs/layout-engine.md).
- This repository: [design.md](design.md), the [README](../README.md).
