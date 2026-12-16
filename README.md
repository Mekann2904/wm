# wm

`wm` is a tiling window manager for macOS. It gives windows an overflow-columns layout through the Accessibility API: columns laid out sideways with a pan, and virtual workspaces that park windows off-screen. It does not need SIP disabled.

- Use: this README. Start at [Use with nix](#use-with-nix), then read [Commands](#commands), [Configuration keys](#configuration-keys) and [Keyboard shortcuts](#keyboard-shortcuts).
- Build and change: [development](docs/development.md) covers the build, the tests, the gates, how to write a plugin, and the layout of the tree.
- Understand: [design](docs/design.md), and the [comparison with AeroSpace, yabai, rift and yashiki](docs/other-window-managers.md).

## Use with nix

The repository root is one profile. `pkgs.callPackage ./wm { … }` returns the package a deployment installs. The flake builds the same profile (`nix build .#default`, `nix flake check`) and a Home Manager module (`darwinHomeManagerModules`). A consumer on an older revision reads [Migrating from `d68fc88`](docs/migration.md) first. `pkgs.callPackage ./wm/lib.nix { }` returns `mkProfile`, the same call with the checks beside the package:

### Four ways to take it

Each block below is a copy of a file this repository builds or evaluates. `python3 tools/readme-examples.py --check` fails when a copy drifts from its source.

**Home Manager, no argument.** Every built-in plugin, no configuration file, the daemon and the bar job of the selection. This is `home-manager/example.nix`; the flake's `homeManager` check builds this home.

```nix
{
  services.wm.enable = true;
}
```

**From the flake.** `minimal` links no plugin and `default` links every built-in one. `nix flake check` builds both.

```sh
nix build .#minimal
nix build .#default
```

**Home Manager, with a setting.** The [settings](#the-nix-settings-argument) are the same as the profile's. This is the `configured` home of `home-manager/check.nix`, which the `homeManager` check builds:

```nix
services.wm.enable = true;
services.wm.settings.core.visible-columns = 3;
```

**A plugin of your own.** The directory holds the plugin as [Writing a plugin](docs/development.md#writing-a-plugin) says, and its suite builds with the package's self-tests. These are the arguments of the fixture cell of `wm-profile.nix`, which the `matrix` check builds; `Fixture` is `tests/fixture-plugin`:

```nix
wm = pkgs.callPackage /path/to/wm {
  plugins = [ "Fixture" ];
  pluginSources.Fixture = ./tests/fixture-plugin;
};
```

### The profile in plain Nix

```nix
wm = pkgs.callPackage "${wmSrc}/lib.nix" { };
profile = wm.mkProfile {
	pluginSources.Tabs = ./wm-plugins/Tabs;
	settings = {
		core.visible-columns = 3;
		core.panel.apps = [ { bundle-identifier = "com.vivaldi.Vivaldi"; launch-argument = "--app=panel"; } ];
		binds."cmd+shift+h" = "move left";
		plugin.wallpaper.directory = "~/Pictures";
	};
};
home.packages = [ profile.package ];
home.checks = [ profile.checks.matrix profile.checks.deployment ];
```

| Profile | Content |
|---|---|
| `package` | What a deployment installs. Without `settings` it is the build output. With `settings` it is an output that carries `share/wm/config.toml`, whose `bin/wm` is a wrapper naming that file in `WM_CONFIG` as the default configuration, and whose build runs `wm check-config` on it. Its `passthru` holds `bare`, `config` and `selection`. |
| `bare` | The compiled build output. One derivation for every `settings`: a settings change rebuilds `config` and `package`, never the Swift build. |
| `config` | The store file `settings` render to, or `null`. `settings = null` installs no configuration; `settings = { }` installs and checks an empty one. |
| `checks.deployment` | `package` itself. Built from one value, the installed package and the checked package are one derivation. |
| `checks.matrix` | The verification matrix (`verify.nix`): the plugin-free, default and fixture-plugin builds with the probe that compares them. Your arguments do not reach it. |
| `cells` | The three cells as profiles. |

| Argument | Content |
|---|---|
| `plugins` | The plugins to link, in this order. When unset, links every directory of `plugins/` and every name of `pluginSources`, each in sort order. `plugins = [ "Wallpaper" "ActiveBorder" ]` selects in that order; every name of `pluginSources` must then be in it. `plugins = []` builds the core alone. |
| `barHost` | Whether the build links the status-bar host. Unset, a non-empty `plugins` links it; `false` links none and refuses a plugin with a bar half. |
| `settings` | The nix [`settings` argument](#the-nix-settings-argument). |

- `pluginSources.<Name>` is the directory that holds the plugin, laid out as [Writing a plugin](docs/development.md#writing-a-plugin) says, or a derivation whose `$out` is that directory. A framework the plugin imports is linked through its import; there is no framework list. The name is the attribute name, not the end of the store path. It must be a Swift identifier (`[A-Za-z_][A-Za-z0-9_]*`). It cannot be a directory of this repository's `plugins/` (`ActiveBorder`, `BarClock`, `DropIndicator`, `InputProfile`, `Launcher`, `Maximize`, `Overview`, `Panel`, `Transitions`, `Wallpaper`, `Zen`).

`verify.nix` shows the profile under five attributes: the cells `minimal`, `default` and `fixture`, their `matrix`, and `personal`, the package of the arguments passed.

A plugin with an `integrations/` directory gets it installed at `share/wm/<Name>/integrations/`.

Nix refuses the following at evaluation time, before the build:

```text
plugins[1] is an integer; a plugin is named by a string
plugins names Nope, which is neither a directory of plugins/ nor a name of pluginSources
pluginSources name '9Tabs' is not a Swift identifier
plugin Overview exists as both a built-in and an external source
pluginSources.Tabs is neither a path nor a derivation
settings is a list; it is an attribute set of core, binds and plugin, or null for no configuration
```

### Enable it

You grant the permissions by hand.

1. In **System Settings > Privacy & Security > Accessibility**, allow the registered `wm-accessibility-host.app`.
2. Allow **Screen Recording** when the first `overview on` asks for it. While it is denied, `overview` does not open and returns an IPC error.
3. Allow **Automation** for **System Events** when the first wallpaper change asks for it. While it is denied, `daemon.log` records the change and nothing else is affected.
4. Run `wm status` and check that `accessibilityTrusted` and `screenCaptureAuthorized` are `true`.

The bundle identifier and the signature of the broker app are separate from the daemon's derivation, so a rebuild does not ask for the Accessibility permission again.

## Commands

`wm usage` prints every command. The main ones:

| Command | Content |
|---|---|
| `daemon`, `bar` | The daemon and the status bar. They are separate processes. `bar` exists only in a build that links the status-bar host. |
| `usage` | Every command this build answers, with the usage of each, on stdout. Exit 0. |
| `check-config` | What the configuration's file says without a daemon, a bar or a plugin running: an unknown key, a section no installed plugin claims, a bind that names no command. Exit status 1 with an issue. |
| `status` | Connection, permissions, configuration issues, frame writes |
| `focus <left\|right\|up\|down\|window-id>` | Move the focus |
| `move <left\|right\|up\|down>` | Move the window |
| `workspace <next\|prev\|N> [--monitor DISPLAY_ID]` | Switch the workspace |
| `move-node-to-workspace <N\|next\|prev> [--follow]` | Move the window to another workspace |
| `pan <+N\|-N>` | Pan sideways |
| `columns <2\|3\|4\|next\|prev> [--monitor DISPLAY_ID]` | Change the number of visible columns |
| `grid [toggle\|on\|off] [--monitor DISPLAY_ID]` | Stop tiling the workspace, or start again. Off, every window sits where it is put |
| `fullscreen [toggle\|on\|off]` | Maximize. A `Maximize` plugin command that keeps its core name |
| `overview <toggle\|on\|off>` | The overview |
| `close` | Close the focused window |
| `panel <toggle\|on\|off\|next\|prev>` | The side panel. A `Panel` plugin command that keeps its core name |
| `zen <toggle\|on\|off\|swap window-id>` | Zen mode. A `Zen` plugin command that keeps its core name |
| `reload-config` | Read the configuration again |
| `prepare-restart` | Put the parked windows back before a restart |

One table holds the commands of a build: the core commands, and the commands the linked plugins declare. The CLI, `check-config`, the binds and the daemon's dispatch read it, so a command one of them refuses, all of them refuse. A command that takes no word refuses one: `wm status extra` prints the reason with the usage and exits 2.

Plugin commands are `<plugin>:<verb>`, as in `wallpaper:toggle` and `launcher:double-tap`. Core command names contain no `:`. Drop the plugin from `plugins`, and its command becomes `unknown command`.

Every command takes `--config PATH` as its first two arguments. Only `daemon`, `bar` and `check-config` read `PATH`. It stands at the front, once: after the command, a second time, or without `PATH`, the usage goes to stderr and the exit is 2. Without it the file is the one `WM_CONFIG` names, else the one of the home directory.

`wm grid` turns tiling off for the workspace of the display under the pointer. Every window of the layout takes one size and stacks in a cascade from the top-left, so the switch is visible; after that each window floats where you put it, as on a plain Mac, and the layout waits in `state.json` with its order. The next `wm grid` brings that layout back, and a window opened while the grid was off becomes a column at the end. Off the grid a window may hang past any display edge, as long as a 24-point strip of it stays on the display. `fullscreen` and `zen` work on a free window as they do on a column, and either chord again brings the free frames back. Bind it to Caps Lock in `[binds]`:

```toml
[binds]
caps-lock = "grid toggle"
```

The daemon uses `~/Library/Application Support/mac-overflow-overview/`:

- `ipc.sock`: the socket of the CLI
- `state.json`: the workspace state. The daemon saves and restores it.
- `daemon.log`: the stderr redirect, up to 4 MB
- `trace.log`: the latency of the AX writes. Enable it with an empty file named `trace.enabled`. It keeps 3 generations of 8 MB.
- The configuration: the `config.toml` of `--config`, else of `WM_CONFIG`, else `~/.config/mac-overflow-overview/config.toml` (for development)

## Configuration keys

The table lists each key, the field the key writes, and the number of product files that read that field. `*` marks an entry that accepts the whole section.

<!-- config-keys -->
| Key | Field | Files that read it |
|---|---|---|
| `animation.duration-ms` | `animationDurationMs` | 3 |
| `animation.windows-move` | `windowsMove` | 1 |
| `animation.workspace-switch` | `workspaceSwitch` | 1 |
| `border.active-angle` | `border.activeAngle` | 1 |
| `border.active-color` | `border.activeColor` | 3 |
| `border.active-color-secondary` | `border.activeColorSecondary` | 2 |
| `border.corner-radius` | `border.cornerRadius` | 1 |
| `border.corner-radius-overrides*` | `border.cornerRadiusOverrides` | 1 |
| `border.inactive-color` | `border.inactiveColor` | 1 |
| `border.size` | `border.size` | 3 |
| `capture.frame-interval-ms` | `captureFrameIntervalMs` | 1 |
| `layout.inner-gap` | `innerGap` | 7 |
| `layout.outer-gap` | `outerGap` | 7 |
| `overview.maximum-scale` | `overviewMaximumScale` | 2 |
| `overview.sidebar-background` | `overviewSidebarBackground` | 1 |
| `plugin.active-border.glow-color` | `ActiveBorderSettings.glowColor` | 2 |
| `plugin.active-border.glow-radius` | `ActiveBorderSettings.glowRadius` | 1 |
| `plugin.launcher.double-tap-argument` | `Tap.argument` | 1 |
| `plugin.launcher.double-tap-bundle-identifier` | `Tap.bundleIdentifier` | 1 |
| `plugin.launcher.double-tap-no-match-argument` | `Tap.noMatchArgument` | 1 |
| `plugin.launcher.triple-tap-argument` | `Tap.argument` | 1 |
| `plugin.launcher.triple-tap-bundle-identifier` | `Tap.bundleIdentifier` | 1 |
| `plugin.launcher.triple-tap-no-match-argument` | `Tap.noMatchArgument` | 1 |
| `plugin.panel.app.bundle-identifier` | `PanelSettings.bundleIdentifier` | 1 |
| `plugin.panel.app.launch-argument` | `PanelSettings.launchArgument` | 1 |
| `plugin.panel.app.owner-name` | `PanelSettings.ownerName` | 1 |
| `plugin.panel.app.title-contains` | `PanelSettings.titleContains` | 1 |
| `plugin.panel.width` | `PanelSettings.width` | 1 |
| `plugin.panel.width-fraction` | `PanelSettings.widthFraction` | 1 |
| `plugin.wallpaper.directory` | `WallpaperSettings.directory` | 1 |
| `plugin.zen.width-fraction` | `ZenSettings.widthFraction` | 1 |
| `visible-columns` | `visibleColumns` | 2 |
<!-- /config-keys -->

The sections are the root (before the first header), the core's `[layout]`, `[animation]`, `[overview]`, `[capture]`, `[border]`, `[border.corner-radius-overrides]` and `[binds]`, and each plugin's `[plugin.<name>]` with its tables. `[panel]` and `[panel.app.<n>]` are older spellings of `[plugin.panel]` and its tables. The panel reads both; a part the file names both ways is one issue.

`animation.duration-ms = 0` (the default) makes switches instant. Above 0 the horizontal pan follows a critically damped spring and ignores the duration; the workspace slide and layout changes keep it. `animation.windows-move = false` lands the pan and the layout changes at once while the workspace switch keeps its slide. A pan moves the real windows: an entering column waits at the display's edge until the camera reaches it, and a leaving one lands at its park once one pixel of it shows, so no window ever crosses into the display next door. Only a workspace switch slides snapshots, unless `animation.workspace-switch = "drain"` moves the real windows instead: the arriving workspace lands at once and the leaving one glides out to the parking corner, and the focus lands when the glide settles (about 360 ms with a column at the far edge, against 170-200 ms for the snapshot cut). `overview.sidebar-background` is the background color of the display column in the overview. Its default is `#141414`. A color is `#rrggbb` or `#rrggbbaa`.

Parsing is lenient. A bad line, meaning one that does not parse, has an unknown key, a value of the wrong type, or a value out of range, resets only that key to its default and emits one issue of the form `line N, [section]: ...`. The other lines apply. The issues appear in `daemon.log` and in `configIssues` of `status`.

The file is not all of TOML. It holds section headers `[name]`, lines of `key = value`, and a comment that starts at a `#` outside quotes and brackets. A value is a number, `true` or `false`, a JSON string or a JSON array of strings. A bare key has letters, digits, `-` and `_`; any other key is a JSON string, as `"com.apple.Safari"`. The nix renderer writes this grammar and nothing else.

`[plugin.<name>]` is read only by that plugin. A key the plugin did not read becomes ``key `x` was not read``. A section for a plugin that is not installed becomes `section [...] belongs to no installed plugin`. `[bar]` belongs to no plugin, so it gets the same report.

`[plugin.active-border]` configures the plugin that draws the border of the focused window while tiling, and of a free window while the grid of its workspace is off. `glow-color` defaults to empty, which turns the glow off. `glow-radius` defaults to 10. Drop the plugin from `plugins` and no border is drawn. A window that lies over the window of the ring covers the ring too, so the ring is cut where they overlap. These two keys used to live in `[border]`; to migrate, move the two lines to `[plugin.active-border]`. Nothing else changes.

### `[binds]`

`[binds]` holds lines of `chord = command`. A chord joins `cmd`, `ctrl`, `opt` and `shift` with `+`, then one key name. The modifiers are optional. A command is a core command name, or the `<plugin>:<verb>` of an installed plugin with its arguments. `none` removes the assignment of that chord.

```toml
[binds]
"cmd+shift+h" = "move left"
cmd+q = none
caps-lock = "wallpaper:toggle"
code:76 = "zen toggle"
```

The lookup checks the user's `[binds]` first, then the chords of `input-profile`. A chord that does not parse, or a command that is not installed, becomes an issue and the line is dropped, so the chord of the plugin applies. The core binds nothing by default, so in a build without `input-profile`, `[binds]` is the only source of chords.

### The nix `settings` argument

`settings` has three parts: `core`, `binds` and `plugin`. Any other top-level attribute fails with ``The option `<name>' does not exist``.

- `core` holds the keys of this README: `core.<section>.<key>`, or a root key directly under `core`, as `core.visible-columns`. Quote a dotted section, as `core."border.corner-radius-overrides"."com.apple.Safari" = 12`. `core.panel.apps` is a list, one `[panel.app.<n>]` each, in order.
- `binds` is an attribute set from chord text to command text.
- `plugin` is an attribute set from plugin name to the keys of that plugin. The schema validates the keys of the plugins in this repository. A section of an external plugin renders as it is, if it is an attribute set.

A value is a boolean, a number, a string, a path or a list of strings. The file writes it as JSON, which `Config.parse` reads back as written: a string keeps a newline, a quote, a backslash and non-ASCII text, a float keeps its digits (`0.0000004` is written `4e-07`, not cut to `0.000000`), and a key or a chord that a bare TOML key cannot hold is quoted, as `cmd+shift+h` and `com.apple.Safari`. A path is copied into the Nix store and the file names it there, so an asset is read without the checkout and stays in the closure. A plain string is copied nowhere. Everything in the store is readable by every user of the machine: the store is not a place for secrets.

Nix evaluates every option before the build. An unknown key fails with ``The option `core.visible-column' does not exist``. A value of the wrong type fails with ``A definition for option `core.visible-columns' is not of type `integer between 2 and 4 (both inclusive)'``. Both errors carry the path of the key.

The build of a `settings` package runs `wm check-config` on the rendered `config.toml`. A `binds` entry that names a command the build does not have (a plugin missing from `plugins`), or a `plugin.<name>` section of a plugin that is not linked, fails the build. `check-config` judges the core keys, the binds and which plugin sections exist. It does not judge the keys inside `[plugin.<name>]`: a plugin reads them itself at start and reports the ones it did not read.

The wrapper's `WM_CONFIG` is the default, so `wm --config /other/file daemon` starts on that file. A running daemon keeps the `config.toml` it read at start, so a changed setting applies from the next start.

## Keyboard shortcuts

Most keys work while you hold Eisu (英数), the Eisu key of a JIS keyboard. The rest are ordinary chords.

| Action | Chord |
|---|---|
| Close the window | Command+Q. Closes the focused window only, not the whole app. |
| Move the window | Hold Eisu and press Q, W, E or R (left, up, down, right). Autorepeat moves again while you hold. |
| Pan | Hold Eisu and press A (left) or F (right) |
| Previous or next workspace | Hold Eisu and press S (up, previous) or D (down, next) |
| Maximize | Option+F |
| Zen | Option+Z |
| Overview | Hold Eisu and press Tab |
| Visible columns | Hold Eisu and press 2, 3 or 4 |

The full default chord table is in the `input-profile` plugin, at `plugins/InputProfile/ProfileChords.swift`. Every chord can be replaced in `[binds]`. Without the plugin, none of them works.

Option is one tap when you press and release it within 0.3 seconds. The `launcher` plugin takes 2 taps and 3 taps (see [Launcher](#launcher)). A long press does not count, and neither does a chord that uses Option as a modifier.

The key names are `a` to `z`, `0` to `9`, `space`, `tab`, `return`, `delete`, `escape`, `help`, `home`, `end`, `page-up`, `page-down`, `forward-delete`, `left`, `right`, `up`, `down`, `f1` to `f20`, `grave`, `minus`, `equal`, `left-bracket`, `right-bracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash` and `caps-lock`. Write every other key as `code:<n>`.

## Status bar

`wm bar` draws the status bar. It is a separate process, so a bar crash does not affect the layout. In a `plugins = []` build, `bar` is an unknown command.

- **Display**: a transparent strip at the top edge of each display, as high as the native menu bar. The `bar-clock` clock (`yyyy/MM/dd HH:mm:ss`) sits in the center.
- **Click**: click the clock to open a popup. The `bar-clock` calendar is on the left of the popup. Click outside the popup to close it.

## Plugins

The nix `plugins` argument selects the plugins at build time. Eleven ship here; the table lists those with keys.

| Public name | Half | What it does | Keys |
|---|---|---|---|
| `active-border` | daemon | Border, corner radius and glow of the focused window, tiled or free | `glow-color`, `glow-radius` |
| `bar-clock` | bar | The clock of the strip and the calendar of the popup | none |
| `input-profile` | daemon | The default chords and the Eisu hold layer | none |
| `launcher` | daemon | Starts an app on Option taps | 6 keys, see [Launcher](#launcher) |
| `panel` | daemon | The side panel and the `panel` command | `width`, `width-fraction`, `app` tables |
| `zen` | daemon | Zen mode and the `zen` command | `width-fraction` |
| `wallpaper` | daemon | The wallpaper picker, the strip at the left edge | `directory` |

Plugin settings go in `[plugin.<public name>]` and its tables `[plugin.<name>.<table>]`. In Nix, a list of attribute sets under a plugin renders one table per entry, none for an empty list. The default plugin order is the sort order of the module names.

### Launcher

Two or three Option taps start an app. Each tap count has a `bundle-identifier`, an `argument` and a `no-match-argument`. An empty `bundle-identifier` disables that count.

`argument` is split at spaces and passed to the app. A word of the form `unix:<directory>/<pattern>` is replaced with the newest `unix:` path among the sockets of that directory that match `<pattern>` (`*` at most once). With no match, the whole `argument` becomes `no-match-argument`. If that is empty too, nothing starts.

```toml
[plugin.launcher]
double-tap-bundle-identifier = "net.kovidgoyal.kitty"
double-tap-argument = "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current"
double-tap-no-match-argument = "--single-instance"
triple-tap-bundle-identifier = "com.vivaldi.Vivaldi"
triple-tap-argument = "--new-window"
```

Here, kitty opens a new OS window in the current directory when it runs, and starts when it does not. `wm launcher:double-tap` starts the same way.

## Limits

- The build needs Swift 5.10 and `apple-sdk_14`.
- macOS does not allow taking over a three-finger swipe, so `wm` does not reproduce it.
- Parking is per corner of the owning monitor. On side-by-side monitors, the body of a parked window shows on the next monitor. A single monitor has no problem.
- Parked windows stay in Mission Control and Cmd+Tab.
- An app in native fullscreen makes a real Space, and `wm` does not manage it.
- Native Spaces work side by side with `wm`: each display and native Space pair has its own workspaces. This uses the read-only CGS SPI, so SIP stays on. A focus flip does not change ownership. No feature moves a window to a Space on another display and then adopts the panel. An unobserved move in Mission Control cannot be resolved, and the window stays in its old context. Persistence covers only the visible and sleeping contexts of one WindowServer lifetime.
- Multiple displays are verified with the fixture only. Real-machine acceptance and safe parking are not done.
