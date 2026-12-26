# How wm works

macOS draws the windows. The wm daemon decides where they belong and asks apps to move them through Accessibility (AX). Apps can reject a move or resize themselves, so the daemon checks the result.

## Overview

Each display has workspaces. Each workspace remembers its columns, focused window, and **viewport**: the part of the row you can see.

In the [README example](../README.md#wm), panning changes the view from **Editor + Terminal** to **Terminal + Browser**. The editor stays open off-screen. Switching workspaces selects a different group of windows instead.

## From input to frame

1. The [daemon](../Sources/WmRuntime/DaemonMain.swift) receives `wm pan +1` and selects the input display.
2. [`Engine.pan`](../Sources/WmKernel/Engine/EngineNavigation.swift) asks [`Model.panViewport`](../Sources/WmCore/Model/Model.swift) for the next position. One step is a column width plus the gap, up to the end of the row.
3. The engine computes the new window positions and sizes. The writer sends AX requests in order for each app. Different apps can respond in parallel.
4. The engine reads the frames back. If a window repeatedly refuses its frame, wm can let it float instead of retrying indefinitely.

![From input to frame](diagrams/input-to-frame.svg)

## When the desktop changes

| Event | How wm responds |
|---|---|
| An app opens or closes a window | Update the window catalog and recalculate the layout. |
| You turn the grid off | Save the column order and let windows move freely. |
| You switch workspaces | Park the old group and restore the new group’s viewport. |
| You lock the screen | Pause cleanup and state writes. A window that AX cannot see may still be open. |
| You restart wm | Restore workspace state from `state.json`. Window IDs last only for the current WindowServer session. |

## Plugins

Nix selects plugins at build time. The daemon gives each plugin a host for commands, input, and window operations. When the plugin stops, the host releases its registrations. The status bar runs in a separate process.

See [Writing a plugin](development.md#writing-a-plugin) or [compare wm with other window managers](other-window-managers.md).

## Diagrams

<details>
<summary>macOS APIs</summary>

![The window manager and Apple's window server](diagrams/window-manager-and-macos.svg)

</details>

<details>
<summary>Window creation and removal</summary>

![Window creation and destruction](diagrams/window-lifecycle.svg)

![The states of a window](diagrams/window-states.svg)

</details>

<details>
<summary>Workspace switches and focus</summary>

![The states of a workspace switch](diagrams/switch-states.svg)

![The states of a focus intent](diagrams/focus-states.svg)

</details>

<details>
<summary>Daemon and bar plugins</summary>

![Plugin lifecycle](diagrams/plugin-lifecycle.svg)

![Bar plugin lifecycle](diagrams/bar-plugin-lifecycle.svg)

</details>

<details>
<summary>Nix build</summary>

![From the nix build to the binary](diagrams/nix-build.svg)

</details>
