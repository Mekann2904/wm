import ActiveBorder
import BarClock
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
        BarClock.Feature.selfTests +
        InputProfile.Feature.selfTests +
        Launcher.Feature.selfTests +
        Maximize.Feature.selfTests +
        Transitions.Feature.selfTests +
        Wallpaper.Feature.selfTests +
        Zen.Feature.selfTests
}
