# wm

A tiling window manager for macOS. Keep windows side by side instead of digging through a stack. Give each project its own workspace and switch back without rearranging anything.

![Overlapping windows give way to a tiled coding workspace. Overview switches to photo editing, then the original coding layout returns.](docs/images/instant-en-ja.gif)

**Watch the demo (23s)** · [English](docs/images/instant-en.mp4) · [日本語](docs/images/instant-ja.mp4) · [No captions](docs/images/instant-plain.mp4)

The demo uses simulated windows and wm’s default instant transitions.

## Who is wm for?

If you use niri or Hyprland on Linux and miss keyboard-driven tiling on macOS, wm may feel familiar. Its scrolling columns are especially close to niri’s layout.

## Make it yours

wm is designed for you to tailor with an AI agent. Start with the actions you use every day and the keys you’ll remember. If you only need two shortcuts, define two.

The default shortcuts live in an optional plugin, [InputProfile](plugins/InputProfile/ProfileChords.swift). Ask your agent to use it as a reference, leave it out of your build, and [define your own shortcuts](docs/usage.md#keyboard-shortcuts). For example:

> I only want shortcuts for panning. Use Control + Option + Left and Right, and leave Command + Q to my apps.

## Use with nix

On an Apple silicon Mac, add this to Home Manager. The example assumes your flake passes `inputs` and names this repository `wm`.

```nix
{ inputs, ... }:
{
  imports = [ inputs.wm.darwinHomeManagerModules.default ];
  targets.darwin.copyApps.enable = true;
  launchd.enable = true;
  services.wm.enable = true;
}
```

Apply the configuration. In **System Settings → Privacy & Security → Accessibility**, allow **wm-accessibility-host.app**. Run `wm status` and check that `accessibilityTrusted` is `true`. Leave SIP enabled.

## Everyday controls

| Action | Command | Default shortcut |
|---|---|---|
| Close the focused window | `wm close` | Eisu + Q or Command + Q |
| Send Command + W to the active app | `wm input-profile:cmd-w` | Eisu + W |
| Open the home folder in Finder | `wm input-profile:finder` | Eisu + E |
| Reload the configuration | `wm reload-config` | Eisu + R |
| Pan left or right | `wm pan -1`, `wm pan +1` | Eisu + A or F |
| Show three columns | `wm columns 3` | Eisu + 3 |
| Switch workspaces | `wm workspace prev`, `wm workspace next` | Eisu + S or D |
| Switch between a Windows Steam game and the previous app | `wm focus game` | Eisu + G |
| Maximize a window | `wm fullscreen` | Option + F |
| Open the overview | `wm overview toggle` | Eisu + Tab |

Eisu (英数) is a key on Japanese keyboards. On other keyboards, [set your own shortcuts](docs/usage.md#keyboard-shortcuts). By default, **Command + Q closes the focused window**, not the app.

Run `wm grid off` to place windows by hand. `wm grid on` restores the layout.

## Reference

[Commands and settings](docs/usage.md) · [Limits](docs/usage.md#limits) · [Design](docs/design.md) · [Development](docs/development.md) · [Migration](docs/migration.md)

<details>
<summary>Nix examples and custom plugins</summary>

### Four ways to take it

Enable the service after importing the module:

```nix
{
  services.wm.enable = true;
}
```

Build without starting the service (no plugins or all built-ins):

```sh
nix build .#minimal
nix build .#default
```

Change the default layout:

```nix
services.wm.enable = true;
services.wm.settings.core.visible-columns = 3;
```

Build with an [external plugin](docs/development.md#writing-a-plugin):

```nix
wm = pkgs.callPackage /path/to/wm {
  plugins = [ "Fixture" ];
  pluginSources.Fixture = ./tests/fixture-plugin;
};
```

`pluginSources.<Name>` points to a plugin directory. Choose a Swift identifier different from the built-ins (`ActiveBorder`, `BarClock`, `DropIndicator`, `InputProfile`, `Launcher`, `Maximize`, `Overview`, `Panel`, `Transitions`, `Wallpaper`, `Zen`).

</details>

<details>
<summary>Configuration keys and Swift fields</summary>

### Configuration keys

`*` marks a whole section.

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

</details>

## License

wm is licensed under the [Apache License 2.0](LICENSE). You can modify it for personal use without publishing your changes.

If you distribute a modified version, include the license, mark changed files, and preserve applicable notices, including the attribution in [NOTICE](NOTICE). See Section 4 for details.

If you publish a fork, we’d appreciate a link to [the original wm repository](https://github.com/Mekann2904/wm) in your README. This is optional.
