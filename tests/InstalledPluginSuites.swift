import ActiveBorder
import BarClock
import InputProfile
import Launcher
import Maximize
import Transitions
import Wallpaper
import Zen
import WmSelfTests

enum InstalledPluginSuites {
    static let selfTestSuites: [SelfTestSuite] =
        ActiveBorder.Feature.selfTests +
        BarClock.Feature.selfTests +
        InputProfile.Feature.selfTests +
        Launcher.Feature.selfTests +
        Maximize.Feature.selfTests +
        Transitions.Feature.selfTests +
        Wallpaper.Feature.selfTests +
        Zen.Feature.selfTests
    static let benches: [PluginBench] =
        ActiveBorder.Feature.benches +
        BarClock.Feature.benches +
        InputProfile.Feature.benches +
        Launcher.Feature.benches +
        Maximize.Feature.benches +
        Transitions.Feature.benches +
        Wallpaper.Feature.benches +
        Zen.Feature.benches
}
