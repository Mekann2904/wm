import AgentMonitor
import BarClock
import CapsOverlay
import ControllerMode
import Dns
import Launcher
import Wallpaper
import OverflowKit
import OverflowSelfTests

enum InstalledPlugins {
    static let plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
        (name: "agent-monitor", daemon: nil, bar: AgentMonitor.Feature.self),
        (name: "bar-clock", daemon: nil, bar: BarClock.Feature.self),
        (name: "caps-overlay", daemon: CapsOverlay.Feature.self, bar: nil),
        (name: "controller-mode", daemon: nil, bar: ControllerMode.Feature.self),
        (name: "dns", daemon: nil, bar: Dns.Feature.self),
        (name: "launcher", daemon: Launcher.Feature.self, bar: nil),
        (name: "wallpaper", daemon: Wallpaper.Feature.self, bar: nil),
    ]
    static let selfTestSuites: [SelfTestSuite] =
        AgentMonitor.Feature.selfTests +
        BarClock.Feature.selfTests +
        CapsOverlay.Feature.selfTests +
        ControllerMode.Feature.selfTests +
        Dns.Feature.selfTests +
        Launcher.Feature.selfTests +
        Wallpaper.Feature.selfTests
}
