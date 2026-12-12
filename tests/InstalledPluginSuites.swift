import ActiveBorder
import ActiveBorderTests
import BarClock
import BarClockTests
import DropIndicator
import DropIndicatorTests
import InputProfile
import InputProfileTests
import Launcher
import LauncherTests
import Maximize
import MaximizeTests
import Overview
import OverviewTests
import Panel
import PanelTests
import Transitions
import TransitionsTests
import Wallpaper
import WallpaperTests
import Zen
import ZenTests
import WmSelfTests

enum InstalledPluginSuites {
    static let selfTestSuites: [SelfTestSuite] =
        ActiveBorder.Feature.selfTests +
        BarClock.Feature.selfTests +
        DropIndicator.Feature.selfTests +
        InputProfile.Feature.selfTests +
        Launcher.Feature.selfTests +
        Maximize.Feature.selfTests +
        Overview.Feature.selfTests +
        Panel.Feature.selfTests +
        Transitions.Feature.selfTests +
        Wallpaper.Feature.selfTests +
        Zen.Feature.selfTests
    static let benches: [PluginBench] =
        ActiveBorder.Feature.benches +
        BarClock.Feature.benches +
        DropIndicator.Feature.benches +
        InputProfile.Feature.benches +
        Launcher.Feature.benches +
        Maximize.Feature.benches +
        Overview.Feature.benches +
        Panel.Feature.benches +
        Transitions.Feature.benches +
        Wallpaper.Feature.benches +
        Zen.Feature.benches
}
