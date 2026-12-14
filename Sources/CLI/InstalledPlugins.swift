import ActiveBorder
import BarClock
import DropIndicator
import InputProfile
import Launcher
import Maximize
import Overview
import Panel
import Transitions
import Wallpaper
import Zen
import WmCore
import WmBarHost

enum InstalledPlugins {
    static let plugins: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
        (name: "active-border", daemon: ActiveBorder.Feature.self, bar: nil),
        (name: "bar-clock", daemon: nil, bar: BarClock.Feature.self),
        (name: "drop-indicator", daemon: DropIndicator.Feature.self, bar: nil),
        (name: "input-profile", daemon: InputProfile.Feature.self, bar: nil),
        (name: "launcher", daemon: Launcher.Feature.self, bar: nil),
        (name: "maximize", daemon: Maximize.Feature.self, bar: nil),
        (name: "overview", daemon: Overview.Feature.self, bar: nil),
        (name: "panel", daemon: Panel.Feature.self, bar: nil),
        (name: "transitions", daemon: Transitions.Feature.self, bar: nil),
        (name: "wallpaper", daemon: Wallpaper.Feature.self, bar: nil),
        (name: "zen", daemon: Zen.Feature.self, bar: nil),
    ]
}

enum InstalledBar {
    static let host: (any BarHost.Type)? = BarMain.self
}
