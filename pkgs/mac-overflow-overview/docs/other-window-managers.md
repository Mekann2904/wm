# Other window managers on the same channels

The [design document](design.md) shows this window manager as a client of Apple's window server: the WindowServer and the apps in one band, the Apple APIs it uses in a second one, its own units in a third. This page puts four other window managers, AeroSpace, yabai, rift and yashiki, in the same three bands, so that the channels can be compared line by line. Each diagram is read from that project's own documentation and source (the links are under the tables) on 2026-11-29. These projects change, so a row is a snapshot and not a promise. The macOS band is the same for all five window managers. What differs is which APIs the middle band holds and what the project puts in the bottom one.

![The window manager and Apple's window server](diagrams/window-manager-and-macos.svg)

The diagram above is this repository's own, repeated from the design document, so that the four below can be read against it.

![AeroSpace and Apple's window server](diagrams/aerospace-and-macos.svg)

AeroSpace has one server and reaches the windows only through Accessibility, plus `_AXUIElementGetWindow` for the window id. It has no windows of its own: a bar and borders come from separate projects that it calls through `exec` hooks.

![yabai and Apple's window server](diagrams/yabai-and-macos.svg)

yabai has a second channel that the others do not have. Its scripting addition is loaded into `Dock.app`, which needs SIP partly disabled, and from there it calls private window-server functions. Hotkeys are not yabai's: skhd is a separate daemon with its own event tap.

![rift and Apple's window server](diagrams/rift-and-macos.svg)

rift links the private SkyLight functions directly and queries the window server for windows, Spaces and notifications. It is the only one of the four that moves real windows through intermediate frames, one Accessibility write per `CADisplayLink` tick.

![yashiki and Apple's window server](diagrams/yashiki-and-macos.svg)

yashiki picks the same two kinds of private function as this repository: `_AXUIElementGetWindow` for the window id and read-only CoreGraphics functions that list the Spaces. Tags are bitmasks, the windows of other tags are parked off-screen, and the layouts are separate executables that answer JSON over stdin and stdout.

The channels:

| | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Language and processes | Swift; one server and the `aerospace` CLI | C; one daemon, the `yabai -m` CLI and the optional addition | Rust; one daemon started by a per-user launchd service, and the `rift-cli` | Rust; one daemon, the `yashiki` CLI over a unix socket, and layout engines as separate executables; configured by an executable `~/.config/yashiki/init` of CLI commands | Swift; the daemon, the bar and one CLI |
| SIP | unchanged | unchanged for the Accessibility path; the addition needs SIP partly disabled | unchanged | unchanged | unchanged |
| Beyond Accessibility | `_AXUIElementGetWindow`, the window id | private window-server functions through the addition: create, destroy, swap and move Spaces, opacity, shadow, sub-layer, sticky, scratchpad, picture in picture | SkyLight private functions, linked directly: Spaces, window queries, window-server notifications | `_AXUIElementGetWindow` for the window id; `CGSCopyManagedDisplaySpaces` and `CGSCopySpacesForWindows`, looked up dynamically and read-only, to inspect the Spaces and to detect native fullscreen ones (`yashiki/src/macos/space.rs`) | `_AXUIElementGetWindow` (`Sources/OverflowKit/Windows/AXKernel.swift:171`) and the read-only `CGSGetActiveSpace` (`Sources/OverflowKit/Spaces/SpaceSight.swift:26`) |
| macOS Spaces | ignored; windows are parked off-screen and one Space per display is recommended | a Space is a workspace; focusing a Space and moving a window to another Space work with SIP on (since 7.1.19 and 7.1.25); creating and removing Spaces needs the addition | workspaces are virtual; tiling is switched on per Space (`Alt + Z`) | tags are bitmasks, not Spaces; the windows of other tags are parked off-screen and a tag switch is instant | each display and Space has its own workspaces, and a Space change swaps the groups (`Sources/OverflowKit/Engine/EngineSpace.swift:50`) |
| Permissions | Accessibility for `AeroSpace.app` | Accessibility for yabai and for skhd; `sudo` to install the addition | Accessibility | Accessibility; macOS 12 or later | Accessibility, granted to the broker app; Screen Recording for the overview; Automation for the wallpaper |

The behaviour:

| | AeroSpace | yabai | rift | yashiki | this repository |
|---|---|---|---|---|---|
| Layout | a tree of tiles and accordion containers | `bsp`, `stack` and `float` | traditional, bsp, master-stack, stack and scrolling | `tatami` (master and stack) and `byobu` (accordion), external engines speaking JSON over stdin and stdout; the outer gap comes from the daemon and the inner gap from the layout; `float` and `ignore` rules | columns laid out sideways with a viewport; maximize, zen and floating |
| Motion | none | none | windows glide through intermediate frames; `animate` and `animation_fps` (documented default 100) configure it | none | a cover of snapshots hides the real move of a switch (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift`); the longest animation is 100 ms (`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift`); off by default |
| Input | its own hotkeys, with binding modes | skhd, a separate daemon whose event tap sits at the head of the event stream; a mouse modifier moves, resizes and swaps | its own keymap, configured in `[keys]` | its own event tap: a matched key is consumed and dispatched; a listen-only mouse-movement tap when auto-raise is on (`yashiki/src/macos/hotkey.rs`) | one event tap of the daemon (`Sources/OverflowKit/UI/InputController.swift:179`); Option is the mouse chord modifier |
| Own windows | none; SketchyBar and JankyBorders are separate projects | none | none; outer and inner gaps only | none documented | slide cover, overview, active border, side panel button and bar, all `NSPanel`s |

Sources:

- AeroSpace: the [guide](https://nikitabobko.github.io/AeroSpace/guide) (workspaces, Spaces, binding modes, `exec`), [`Package.swift`](https://github.com/nikitabobko/AeroSpace/blob/main/Package.swift) (the `PrivateApi` target), [discussion 1360](https://github.com/nikitabobko/AeroSpace/discussions/1360) (the frame write through `Ax.sizeAttr` and `Ax.topLeftCornerAttr`).
- yabai: the [README](https://github.com/asmvik/yabai) and [`doc/yabai.asciidoc`](https://github.com/asmvik/yabai/blob/master/doc/yabai.asciidoc) (the addition at `/Library/ScriptingAdditions/yabai.osax` and the commands that need it), [`src/yabai.c`](https://raw.githubusercontent.com/asmvik/yabai/master/src/yabai.c) (the sockets `/tmp/yabai_${USER}.socket` and `/tmp/yabai-sa_${USER}.socket`), the [SIP wiki page](https://github.com/asmvik/yabai/wiki/Disabling-System-Integrity-Protection/0b75fef379c579096b2a51d6a0ddeb92ebe12130), the [`CHANGELOG.md`](https://github.com/asmvik/yabai/blob/master/CHANGELOG.md) (7.1.19 and 7.1.25); [skhd](https://github.com/asmvik/skhd) and its [`src/event_tap.c`](https://raw.githubusercontent.com/asmvik/skhd/master/src/event_tap.c).
- rift: [`src/sys/skylight.rs`](https://github.com/acsandmann/rift/blob/main/src/sys/skylight.rs), [`src/sys/axuielement.rs`](https://github.com/acsandmann/rift/blob/main/src/sys/axuielement.rs), [`src/sys/hotkey.rs`](https://github.com/acsandmann/rift/blob/main/src/sys/hotkey.rs), [`src/actor/reactor/animation.rs`](https://github.com/acsandmann/rift/blob/main/src/actor/reactor/animation.rs), the wiki's [CLI page](https://github.com/acsandmann/rift/wiki/CLI), [workspaces and displays](https://acsandmann.github.io/rift-docs/guides/workspaces/), the configuration reference ([general](https://acsandmann.github.io/rift-docs/reference/configuration/general/), [layouts](https://acsandmann.github.io/rift-docs/reference/configuration/layouts/)).
- yashiki: the [README](https://github.com/typester/yashiki) (install, tags, rules, layouts, commands), [`yashiki/src/macos/accessibility.rs`](https://raw.githubusercontent.com/typester/yashiki/main/yashiki/src/macos/accessibility.rs), [`hotkey.rs`](https://raw.githubusercontent.com/typester/yashiki/main/yashiki/src/macos/hotkey.rs), [`space.rs`](https://raw.githubusercontent.com/typester/yashiki/main/yashiki/src/macos/space.rs), [`src/ipc/server.rs`](https://raw.githubusercontent.com/typester/yashiki/main/yashiki/src/ipc/server.rs) (the sockets), the [quick start](https://github.com/typester/yashiki/blob/main/docs/quick-start.md), the [layout engine protocol](https://github.com/typester/yashiki/blob/main/docs/layout-engine.md).

