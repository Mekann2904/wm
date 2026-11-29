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
import OverflowSelfTests

enum InstalledPluginSuites {
    static let selfTestSuites: [SelfTestSuite] =
        ActiveBorder.Feature.selfTests +
        AgentMonitor.Feature.selfTests +
        BarClock.Feature.selfTests +
        CapsOverlay.Feature.selfTests +
        ControllerMode.Feature.selfTests +
        Dns.Feature.selfTests +
        InputProfile.Feature.selfTests +
        Launcher.Feature.selfTests +
        Maximize.Feature.selfTests +
        Transitions.Feature.selfTests +
        Wallpaper.Feature.selfTests +
        Zen.Feature.selfTests
}
