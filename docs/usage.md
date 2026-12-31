# Using wm

[Setup](../README.md#use-with-nix) · [Shortcuts](#keyboard-shortcuts) · [Settings](#settings) · [Plugins](#plugins) · [Limits](#limits)

## Commands

Run `wm usage` to see what your build supports. Prefix each command below with `wm`.

| Command | Action |
|---|---|
| `status` | Connection, permissions, configuration issues, frame writes |
| `focus <left\|right\|up\|down\|window-id>` | Move the focus |
| `focus game` | Switch to a running Wine game under `steamapps/common`, or to the visible Windows Steam client. Repeat to return to the previous app. |
| `move <left\|right\|up\|down>` | Move the window |
| `workspace <next\|prev\|N> [--monitor DISPLAY_ID]` | Switch the workspace |
| `move-node-to-workspace <N\|next\|prev> [--follow]` | Move the window to another workspace |
| `pan <+N\|-N>` | Pan sideways |
| `columns <2\|3\|4\|next\|prev> [--monitor DISPLAY_ID]` | Change the number of visible columns |
| `grid off`, `grid on` | Switch between free placement and tiling |
| `close` | Close the focused window |
| `prepare-restart` | Save state and keep parked windows parked for the next daemon |

Each display has its own workspaces. Turning the grid off saves the column order. Turn it back on to restore the layout. New windows appear at the end.

## Keyboard shortcuts

Hold Eisu (英数) to use the [default controls](../README.md#everyday-controls). Eisu + Q runs `close`, just like the default Command + Q binding. Eisu + W sends Command + W to the active app. Eisu + E opens your home folder in Finder. Eisu + R reloads the wm configuration. Option + Z toggles Zen mode.

Press Eisu + G to switch to a Windows Steam game and again to return to the previous app. On other keyboards, add `"ctrl+opt+g" = "focus game"` under `[binds]`. The shortcut changes app focus without resizing the game. Wine exposes the Steam library's position but not its size through Accessibility. With the Steam bridge's `~/.config/mac-steam-bridge/resize-window` helper installed, wm can resize the library down to 1010 × 600. Without the helper, wm moves the library at its current size.

To pan without Eisu and restore the app’s Command + Q shortcut, add these bindings:

```toml
[binds]
"ctrl+opt+left" = "pan -1"
"ctrl+opt+right" = "pan +1"
"cmd+q" = none
```

Combine `cmd`, `ctrl`, `opt`, and `shift` with a [key name](../Sources/WmCore/Contract/KeyNames.swift) or a code such as `code:76`. Your bindings override [InputProfile](../plugins/InputProfile/ProfileChords.swift). Without that plugin, only your own shortcuts apply.

## Settings

### Home Manager

```nix
services.wm.settings = {
  core.visible-columns = 3;
  binds."cmd+shift+h" = "move left";
  plugin.wallpaper.directory = "~/Pictures";
};
```

Use `core` for layout and appearance, `binds` for shortcuts, and `plugin` for plugin settings. Nix validates types and runs `wm check-config` during the build. Keep secrets out of the Nix store.

### Local files

The daemon uses `--config PATH` first, then `WM_CONFIG`, then `~/.config/mac-overflow-overview/config.toml`. The Nix wrapper sets `WM_CONFIG` when the package includes settings.

```toml
visible-columns = 3

[layout]
inner-gap = 8

[animation]
duration-ms = 80
```

Choose 2, 3, or 4 columns. Set `duration-ms` between 0 and 100. Use 0 for instant transitions. See the [full key list](../README.md#configuration-keys).

Run `wm --config PATH check-config` to validate a file. Use `wm reload-config` to reread the current file. Restart the daemon to select another file.

### Window rules

Give each rule a unique name. The first matching rule in file order wins.

```toml
[window.rule.preview]
app-id = "com.apple.Safari"
title-contains = "Preview"
action = "float"

[window.rule.safari]
app-id = "com.apple.Safari"
action = "tile"

[window.rule.helper]
owner = "Example Helper"
action = "ignore"
```

Use at least one selector. All selectors must match. `app-id` matches the bundle identifier and `owner` matches the process owner name exactly. `title-contains` matches a literal substring of the initial title. All comparisons are case-sensitive.

`float` keeps the window managed outside the grid. `tile` uses normal grid placement. `ignore` leaves the window to the app. Rules only apply to windows that pass the platform's safety checks. Reloading changes future admissions, not existing placements. Restart to check open windows again. Later title changes do not trigger a rule.

In Nix, use an ordered list:

```nix
settings.core.window.rule = [
  { app-id = "com.apple.Safari"; title-contains = "Preview"; action = "float"; }
  { owner = "Example Helper"; action = "ignore"; }
];
```

## Plugins

The default package includes all plugins. The minimal package has no bar, default shortcuts, or plugin commands. Set `plugins = [ "Overview" "InputProfile" ];` to build with just those two.

| Public name | Half | What it does | Keys |
|---|---|---|---|
| `active-border` | daemon | Border, corner radius and glow of the focused window, tiled or free | `glow-color`, `glow-radius` |
| `bar-clock` | bar | The clock of the strip and the calendar of the popup | none |
| `drop-indicator` | daemon | Shows where a dragged window will land | none |
| `input-profile` | daemon | The default chords and the Eisu hold layer | none |
| `launcher` | daemon | Searches installed apps or launches an app on Option taps | 6 keys, see [Launcher](#launcher) |
| `maximize` | daemon | Maximizes a window with `fullscreen` | none |
| `overview` | daemon | Shows window previews with `overview` | See `overview.*` in [configuration keys](../README.md#configuration-keys) |
| `transitions` | daemon | Animates layout changes and workspace switches | See `animation.*` in [configuration keys](../README.md#configuration-keys) |
| `panel` | daemon | The side panel and the `panel` command | `width`, `width-fraction`, `app` tables |
| `zen` | daemon | Zen mode and the `zen` command | `width-fraction` |
| `wallpaper` | daemon | The wallpaper picker, the strip at the left edge | `directory` |

Overview requires **Screen Recording**. Wallpaper changes require **Automation** access to System Events. Neither permission is needed for basic tiling.

### Launcher

Run `wm launcher:toggle` to open or close application search. Type a name, use the arrow keys to select a result, then press Return to launch it or Escape to dismiss. Control-P pins or unpins the selected application.

To use Command-Space, disable the standalone `mac-launcher` (and the Spotlight shortcut if enabled), then add this binding:

```toml
[binds]
"cmd+space" = "launcher:toggle"
```

Tap Option twice or three times to launch an app. Each tap must last at most 0.3 seconds. An empty bundle identifier disables that action.

```toml
[plugin.launcher]
double-tap-bundle-identifier = "net.kovidgoyal.kitty"
double-tap-argument = "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current"
double-tap-no-match-argument = "--single-instance"
triple-tap-bundle-identifier = "com.vivaldi.Vivaldi"
triple-tap-argument = "--new-window"
```

Here, two taps open a kitty window and three start Vivaldi. The launcher replaces `unix:<directory>/<pattern>` with the newest matching socket. If none matches, it uses `no-match-argument`.

## Troubleshooting

- **A shortcut does nothing:** Check `wm usage` for the command and `wm status` for `configIssues`.
- **Windows do not move:** Check `accessibilityTrusted` in `wm status`. For Overview, also check `screenCaptureAuthorized`.
- **Logs and state:** Look in `~/Library/Application Support/mac-overflow-overview/` for `daemon.log`, `state.json`, and `ipc.sock`. Create `trace.enabled` there to record frame writes in `trace.log`.

## Limits

- Parked windows stay in Mission Control and Command + Tab. Parts may appear on a neighboring display. Multi-display behavior still needs real-device testing.
- Each display and native Space has its own workspaces. wm does not manage native fullscreen windows and can miss moves made in Mission Control.
- macOS reserves the three-finger swipe.
