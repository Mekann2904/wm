import ActiveBorder
import BarClock
import InputProfile
import Launcher
import Maximize
import Transitions
import Wallpaper
import Zen
import OverflowKit

enum InstalledPlugins {
    static let plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
        (name: "active-border", daemon: ActiveBorder.Feature.self, bar: nil),
        (name: "bar-clock", daemon: nil, bar: BarClock.Feature.self),
        (name: "input-profile", daemon: InputProfile.Feature.self, bar: nil),
        (name: "launcher", daemon: Launcher.Feature.self, bar: nil),
        (name: "maximize", daemon: Maximize.Feature.self, bar: nil),
        (name: "transitions", daemon: Transitions.Feature.self, bar: nil),
        (name: "wallpaper", daemon: Wallpaper.Feature.self, bar: nil),
        (name: "zen", daemon: Zen.Feature.self, bar: nil),
    ]
}

enum InstalledBar {
    static let host: (any BarHost.Type)? = BarMain.self
}
