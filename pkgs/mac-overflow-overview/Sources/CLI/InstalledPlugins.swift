import ActiveBorder
import AgentMonitor
import BarClock
import CapsOverlay
import ControllerMode
import Dns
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
        (name: "agent-monitor", daemon: nil, bar: AgentMonitor.Feature.self),
        (name: "bar-clock", daemon: nil, bar: BarClock.Feature.self),
        (name: "caps-overlay", daemon: CapsOverlay.Feature.self, bar: nil),
        (name: "controller-mode", daemon: nil, bar: ControllerMode.Feature.self),
        (name: "dns", daemon: nil, bar: Dns.Feature.self),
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
