import AppKit
import CoreGraphics
import Foundation
@testable import Panel
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in panelRecordMatchingRules(&test) },
        { test in panelWaitsForALateTitleMarker(&test) },
        { test in panelClaimsWaitForTheTransition(&test) },
        { test in regionAnswersWithoutADock(&test) },
        { test in regionClaimsWaitOnTheWindowsDisplay(&test) },
        { test in panelVacantClaims(&test) },
        { test in panelResizeKeepsItsOrigin(&test) },
        { test in panelContextRoundTrips(&test) },
        { test in panelCommandsThroughThePlugin(&test) },
        { test in panelSlideCoverGeometry(&test) },
        { test in panelFrameGeometry(&test) },
        { test in panelWidthFractionRules(&test) },
        { test in panelConfiguredWidthRules(&test) },
        { test in panelTilingReservation(&test) },
        { test in panelContentRecovery(&test) },
        { test in panelRefillSurvivesDisplayRebuild(&test) },
        { test in panelRefillFiresAfterTheProductionDelay(&test) },
        { test in panelSweepReadsTheWindowServerThroughTheSeam(&test) },
        { test in panelSpuriousDestroyKeepsTheLiveWindow(&test) },
        { test in panelCloseDropsThePendingRefill(&test) },
        { test in panelStopDropsItsDeadlines(&test) },
        { test in panelRefillFillsTheLostSlot(&test) },
        { test in panelTitleWaitEndsWithTheWindow(&test) },
        { test in panelLaunchThrottleYieldsToRecovery(&test) },
        { test in panelLaunchThatCannotRefillGivesUp(&test) },
        { test in panelCloseBudgetStopsTheRelaunchLoop(&test) },
        { test in panelCloseBudgetIgnoresExpectedLossesAndQuits(&test) },
        { test in panelCloseBudgetResetsOnEveryOpen(&test) },
        { test in panelCloseBudgetIgnoresConfirmedEngineLosses(&test) },
        { test in panelCloseBudgetResetsOnASpaceRestore(&test) },
        { test in panelCloseBudgetDropsAMarkWhenTheSlotTakesTheRecordAgain(&test) },
        { test in panelCloseBudgetDropsAMarkWhenTheSweepSeesTheWindowAlive(&test) },
        { test in panelCloseBudgetWaitsForASecondSweepSighting(&test) },
        { test in panelCloseBudgetSpaceRestoreDropsAMark(&test) },
        { test in panelCloseBudgetResetsWhenTheAppQuitsBeforeTheDestroy(&test) },
        { test in panelCloseBudgetClearsMarksWhenTheDockTrips(&test) },
        { test in panelCloseBudgetSweepClearsWhenTheAppIsGone(&test) },
        { test in panelCloseBudgetResetsOnASlotSwitch(&test) },
        { test in panelAdoptionAndToggle(&test) },
        { test in panelBackgroundClaimRules(&test) },
        { test in panelNeverStealsAssignedWindow(&test) },
        { test in panelAdoptionDoorsLeaveForeignWindowsAlone(&test) },
        { test in panelUserResizeIsRemembered(&test) },
        { test in panelSavedWidthFitsTheCurrentWorkArea(&test) },
        { test in panelConfiguredWidthFitsTheCurrentWorkArea(&test) },
        { test in panelOpenOnSuspendedDisplayDocksOnResume(&test) },
        { test in panelUserResizePreviewsLive(&test) },
        { test in panelBoundarySplitterWorksFromTilingSide(&test) },
        { test in cornerResizeMovesBothAxes(&test) },
        { test in panelMultiSlotCycle(&test) },
        { test in panelReloadReconcilesSlots(&test) },
        { test in panelTitleDecisionHoldsTiling(&test) },
        { test in panelKnownTitleDecidesAtIntake(&test) },
        { test in panelReservedRegionFillIsIdempotent(&test) },
        { test in panelMaximizeCoversTiling(&test) },
        { test in panelTogglePresizesOffscreenHorizontalScrollColumns(&test) },
        { test in panelSnapshotSurvivesPanelFocus(&test) },
        { test in panelDoesNotAdoptAClaimedWindow(&test) },
        { test in panelPluginClaimsTheRegion(&test) },
        { test in panelReloadFindsTheNewSlots(&test) },
        { test in panelSettingsReadTheSection(&test) },
        { test in panelRecoveryAgesTheFollowMouseKey(&test) },
        { test in panelShutdownUnparksItsWindows(&test) },
        { test in panelWidthReturnsToTheConfiguredOne(&test) },
        { test in panelUsesDockDisplaySpace(&test) },
        { test in panelAdmissionFollowsTheDockedWindowDisplay(&test) },
        { test in panelWidthSurvivesDisplayLoss(&test) },
        { test in deliveryPanelDestroyDropsGiveUp(&test) },
        { test in deliveryRebuiltPanelWindowDropsGiveUp(&test) },
    ]
}


private final class PanelLaunchCounter {
    var count = 0
}

/// What a panel test gives its kernel and its panel: the kernel's configuration, with the keys
/// the tests set on it, and the panel's own settings beside them, which in production the
/// plugin reads from its section.
struct PanelTestConfig {
    var core = Config()
    var panel = PanelSettings()

    var innerGap: Double {
        get { core.innerGap }
        set { core.innerGap = newValue }
    }
    var outerGap: Double {
        get { core.outerGap }
        set { core.outerGap = newValue }
    }
    var animationDurationMs: Double {
        get { core.animationDurationMs }
        set { core.animationDurationMs = newValue }
    }
    var visibleColumns: Int {
        get { core.visibleColumns }
        set { core.visibleColumns = newValue }
    }

    /// The configuration file that holds the panel's settings, as an installed one does: the
    /// keys the tests set on the kernel, the section under its alias, and one `[panel.app.<n>]`
    /// table per slot.
    var file: ConfigLoad {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        var text = "visible-columns = \(core.visibleColumns)\n[layout]\ninner-gap = \(core.innerGap)\n"
            + "outer-gap = \(core.outerGap)\n[animation]\nduration-ms = \(core.animationDurationMs)\n"
            + "[panel]\nwidth-fraction = \(panel.widthFraction)\nwidth = \(panel.width)\n"
        for (index, app) in panel.apps.enumerated() {
            text += "[panel.app.\(index + 1)]\nbundle-identifier = \(quoted(app.bundleIdentifier))\n"
                + "owner-name = \(quoted(app.ownerName))\ntitle-contains = \(quoted(app.titleContains))\n"
                + "launch-argument = \(quoted(app.launchArgument))\n"
        }
        return Config.parse(text)
    }
}

/// A panel on this kernel, as the Panel plugin builds one: it reads the kernel's configuration
/// for the gaps and `settings` for its own, and no app is running until the test says so.
func panel(_ fixture: RegionKernelFixture, settings: PanelSettings = PanelSettings()) -> PanelController {
    let controller = fixture.claim { PanelController(source: $0, config: { fixture.configuration }, appIsRunning: { _ in false }) }!
    controller.settings = settings
    return controller
}

/// A kernel with recorded deadlines and a panel claimed on it; nothing in it waits for time.
func panelTimedFixture(
    monitors: [MonitorInfo], config: PanelTestConfig = PanelTestConfig()
) -> (fixture: RegionKernelFixture, controller: PanelController, deadlines: RecordingDeadlines) {
    let fixture = RegionKernelFixture(monitors: monitors, config: config.core, deadlines: RecordingDeadlines())
    return (fixture, panel(fixture, settings: config.panel), fixture.deadlines)
}

/// A reload of `config` in the daemon's order, for a controller built without the plugin: the
/// panel reads its section first, then the kernel's configuration changes.
func reload(_ fixture: RegionKernelFixture, _ controller: PanelController, _ config: PanelTestConfig) {
    controller.settings = PanelSettings(config.file.pluginSettings(for: "panel"))
    fixture.reload(config.core)
}

extension PanelController {
    /// Refills the slot the panel shows, as the `panel` command's refill does.
    func panelRefillDueNow() {
        panelRefillDueNow(slot: panel?.selected ?? 0)
    }
}

func budgetMonitor() -> MonitorInfo {
        MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
    }

func budgetConfig() -> PanelTestConfig {
        var config = PanelTestConfig()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            PanelApp(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        return config
    }

func budgetWindow(_ id: Int) -> WindowRecord {
        return SelfTest.record(
            windowID: WindowId(id),
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    }

/// Docks a budget window on the fixture's panel.
func dockBudgetWindow(_ fixture: RegionKernelFixture, _ controller: PanelController, _ id: Int) -> Bool {
    let record = budgetWindow(id)
    fixture.register(record)
    return controller.adoptPanel(record)
}

/// A tiled window of `owner` for the panel suite, as the daemon's first sight of one records it.
private func panelSuiteRecord(
    _ id: WindowId, on monitor: MonitorInfo, space: Int? = nil, owner: String = "Panel suite",
    title: String = "", frame: Box? = nil, pid: pid_t = 993_001
) -> WindowRecord {
    let record = SelfTest.record(
        windowID: id, pid: pid, ownerName: owner, title: title,
        classification: .tiled,
        frame: frame ?? Box(x: monitor.frame.x + 100, y: monitor.frame.y + 100, width: 400, height: 400))
    SelfTest.update(record, space: space)
    return record
}

private func panelSuiteDisplay(_ id: MonitorId, x: Double) -> MonitorInfo {
    MonitorInfo(
        id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800), frame: Box(x: x, y: 0, width: 1000, height: 800))
}

func panelRecordMatchingRules(_ test: inout SelfTest) {
    func record(owner: String) -> WindowRecord {
        SelfTest.record(
            windowID: WindowId(1),
            pid: 111,
            ownerName: owner,
            title: "",
            classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
    }
    test.check(
        !PanelController.panelRecordMatches(
            record: record(owner: "Vivaldi"),
            bundleIdentifier: "com.vivaldi.Vivaldi",
            ownerName: ""
        ),
        "bundle-id-only config never matches a window without a bundle id"
    )
    test.check(
        PanelController.panelRecordMatches(
            record: record(owner: "Vivaldi"),
            bundleIdentifier: "com.vivaldi.Vivaldi",
            ownerName: "Vivaldi"
        ),
        "owner-name fallback matches the window-server owner"
    )
    test.check(
        !PanelController.panelRecordMatches(
            record: record(owner: "kitty"),
            bundleIdentifier: "",
            ownerName: "Vivaldi"
        ),
        "owner-name mismatch does not match"
    )
    test.check(
        !PanelController.panelRecordMatches(
            record: record(owner: "kitty"),
            bundleIdentifier: "",
            ownerName: ""
        ),
        "empty config (disabled panel) matches nothing"
    )
}

func panelWaitsForALateTitleMarker(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.animationDurationMs = 0
    config.innerGap = 8
    config.outerGap = 8
    config.panel.apps = [
        PanelApp(
            bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""
        )
    ]
    let display = SelfTest.isolatedDisplay(911, x: 300_000)
    func launchWindow(_ id: WindowId) -> WindowRecord {
        let record = SelfTest.record(
            windowID: id,
            pid: 993_002,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        SelfTest.update(record, space: 7)
        return record
    }

    let fixture = RegionKernelFixture(monitors: [display], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7]
    let launched = launchWindow(WindowId(9_910_001))
    fixture.register(launched)
    controller.panelLaunchPending = true
    fixture.newcomer(launched)
    test.check(
        fixture.tiledAssignment(of: launched.windowID) == nil
            && fixture.regionHolds(launched.windowID),
        "a panel window that reports its title after mapping waits instead of tiling as a column"
    )
    SelfTest.update(launched, title: "overflow-panel")
    fixture.titleKnown(launched.windowID)
    test.check(
        controller.panelSelectedWindow() == launched.windowID
            && fixture.tiledAssignment(of: launched.windowID) == nil,
        "the late title marker docks the panel window outside every column"
    )

    let timed = panelTimedFixture(monitors: [display], config: config)
    let silentEngineFixture = timed.fixture
    let silentEngineController = timed.controller
    silentEngineFixture.activeSpaceID = 7
    silentEngineFixture.spaceOfDisplay = [display.id: 7]
    let silent = launchWindow(WindowId(9_910_002))
    silentEngineFixture.register(silent)
    silentEngineController.panelLaunchPending = true
    silentEngineFixture.newcomer(silent)
    test.check(
        silentEngineFixture.regionHolds(silent.windowID),
        "fixture: a title-less panel window waits on its grace deadline"
    )
    test.check(timed.deadlines.armedDelays.last == PanelController.panelTitleGraceSeconds,
          "fixture: the wait for a title is one deadline of the grace period")
    timed.deadlines.fireAll()
    test.check(
        !silentEngineFixture.regionHolds(silent.windowID)
            && silentEngineFixture.tiledAssignment(of: silent.windowID) != nil,
        "a title that never arrives falls back to a normal column after the grace deadline"
    )
}

/// The kernel keeps every claim the panel makes while a transition runs and hands them
/// over once it ends; a claim the panel can no longer honour is dropped there.
func panelClaimsWaitForTheTransition(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.animationDurationMs = 0
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(912, x: 310_000)
    let fixture = RegionKernelFixture(monitors: [display], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7]
    func launchWindow(_ id: WindowId) -> WindowRecord {
        let record = SelfTest.record(
            windowID: id,
            pid: 993_003,
            ownerName: "kitty",
            title: "overflow-panel",
            classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        SelfTest.update(record, space: 7)
        return record
    }
    let first = launchWindow(WindowId(9_920_001))
    let second = launchWindow(WindowId(9_920_002))
    let third = launchWindow(WindowId(9_920_003))
    fixture.register(first)
    fixture.register(second)
    fixture.register(third)
    fixture.installScriptedTransitions()
    fixture.holdTransition([third.windowID], on: display.id)
    for record in [first, second, third] { fixture.newcomer(record) }
    test.check(
        fixture.pendingRegionClaims == [first.windowID, second.windowID, third.windowID]
            && [first, second, third].allSatisfy { fixture.assignment(of: $0.windowID) == nil },
        "three panel windows seen during a transition wait without taking a column"
    )
    fixture.stopTransitions(on: display.id)
    fixture.drainPendingAdoptions(on: display.id)
    test.check(
        controller.isPanelWindow(first.windowID) && controller.isPanelWindow(second.windowID)
            && fixture.pendingRegionClaims.isEmpty,
        "once the transition ends every waiting claim the panel can honour docks"
    )
    test.check(
        !controller.isPanelWindow(third.windowID) && fixture.assignment(of: third.windowID) != nil,
        "a waiting claim with no free slot is not forced into the dock: the window takes a column"
    )
}

/// An owner that docks nothing answers so: no monitor, no reservation, no windows and no
/// cover, and the kernel lays the whole work area out and owns none of the windows.
func regionAnswersWithoutADock(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(914, x: 330_000)
    let fixture = RegionKernelFixture(monitors: [display], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    controller.panelLaunch = { _, _ in }
    let dock = SelfTest.record(
        windowID: WindowId(9_930_001), pid: 993_004,
        ownerName: "kitty", title: "overflow-panel", classification: .tiled,
        frame: Box(x: 330_000 + 660, y: 8, width: 332, height: 784)
    )
    SelfTest.update(dock, offScreen: false)
    fixture.register(dock)
    test.check(
        fixture.region.regionMonitor == nil && fixture.region.regionReservation == nil
            && fixture.region.regionWindows.isEmpty && fixture.heldRegionWindows.isEmpty
            && fixture.region.cover(of: display.workArea, on: display) == nil
            && !fixture.isOwned(dock.windowID),
        "an owner that docks nothing answers nothing"
    )
    test.check(
        test.near(fixture.tilingArea(for: display).width, display.workArea.width - 2 * config.outerGap),
        "the kernel lays the whole work area out while nothing is docked"
    )
    test.check(controller.setPanel(.on), "fixture: the dock opens on the window's display")
    test.check(
        fixture.region.regionMonitor == display.id
            && fixture.region.regionReservation?.reserves == true
            && fixture.region.regionWindows == [dock.windowID]
            && fixture.region.cover(of: display.workArea, on: display) != nil
            && fixture.isOwned(dock.windowID),
        "once docked the owner answers its display, its reservation, its window and a cover"
    )
}

/// A claim waits for the transition on the window's display, not the region's, and drains
/// when that display publishes.
func regionClaimsWaitOnTheWindowsDisplay(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.animationDurationMs = 0
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let dockDisplay = SelfTest.isolatedDisplay(915, x: 340_000)
    let farDisplay = SelfTest.isolatedDisplay(916, x: 500_000)
    let fixture = RegionKernelFixture(monitors: [dockDisplay, farDisplay], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [dockDisplay.id: 7, farDisplay.id: 7]
    controller.panelLaunch = { _, _ in }
    func window(_ id: WindowId, on display: MonitorInfo) -> WindowRecord {
        let record = SelfTest.record(
            windowID: id, pid: 993_005,
            ownerName: "kitty", title: "overflow-panel", classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        return record
    }
    let docked = window(WindowId(9_940_001), on: dockDisplay)
    fixture.register(docked)
    test.check(controller.setPanel(.on), "fixture: the dock opens on the first display")
    test.check(fixture.region.regionMonitor == dockDisplay.id, "fixture: the region is docked away from the second display")

    let late = window(WindowId(9_940_002), on: farDisplay)
    fixture.register(late)
    fixture.installScriptedTransitions()
    fixture.holdTransition([late.windowID], on: farDisplay.id)
    fixture.newcomer(late, titleKnown: false)
    fixture.titleKnown(late.windowID)
    test.check(
        fixture.pendingRegionClaims == [late.windowID] && !controller.isPanelWindow(late.windowID),
        "a title that ends its wait during a slide on the window's display defers the claim"
    )
    fixture.stopTransitions(on: farDisplay.id)
    fixture.drainPendingAdoptions(on: farDisplay.id)
    test.check(
        controller.isPanelWindow(late.windowID) && fixture.pendingRegionClaims.isEmpty,
        "the publication of the window's display drains the claim"
    )
}

/// A pass claims a vacant slot from a window the panel is entitled to; a quiet tick does
/// not, and a window without a marker waits for the user's explicit request.
func panelVacantClaims(_ test: inout SelfTest) {
    let display = SelfTest.isolatedDisplay(913, x: 320_000)
    func markedConfig(_ marker: String) -> PanelTestConfig {
        var config = PanelTestConfig()
        config.animationDurationMs = 0
        config.panel.apps = [
            PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: marker, launchArgument: "")
        ]
        return config
    }
    func scanWindow(_ id: WindowId, title: String) -> WindowRecord {
        let record = SelfTest.record(
            windowID: id,
            pid: 993_004,
            ownerName: "kitty",
            title: title,
            classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        SelfTest.update(record, space: 7)
        return record
    }
    let markedFixture = RegionKernelFixture(monitors: [display], config: markedConfig("overflow-panel").core)
    let markedController = panel(markedFixture, settings: markedConfig("overflow-panel").panel)
    markedFixture.activeSpaceID = 7
    markedFixture.spaceOfDisplay = [display.id: 7]
    let marker = scanWindow(WindowId(9_930_001), title: "overflow-panel")
    markedFixture.register(marker)
    markedFixture.region.settle(now: markedFixture.clock(), changed: false, locations: nil)
    test.check(!markedController.isPanelWindow(marker.windowID), "a tick that found nothing changed claims no window")
    markedFixture.region.settle(now: markedFixture.clock(), changed: true, locations: nil)
    test.check(markedController.isPanelWindow(marker.windowID), "a pass claims the vacant slot from a marked window")

    let plainFixture = RegionKernelFixture(monitors: [display], config: markedConfig("").core)
    let plainController = panel(plainFixture, settings: markedConfig("").panel)
    plainFixture.activeSpaceID = 7
    plainFixture.spaceOfDisplay = [display.id: 7]
    let unmarked = scanWindow(WindowId(9_930_002), title: "")
    plainFixture.register(unmarked)
    plainFixture.region.settle(now: plainFixture.clock(), changed: true, locations: nil)
    test.check(!plainController.isPanelWindow(unmarked.windowID), "a pass leaves an unmarked window alone")
    plainFixture.region.claimVacant(explicit: true, locations: nil)
    test.check(plainController.isPanelWindow(unmarked.windowID), "the user's request claims it")
}

/// The owner answers a resize's origin when the gesture begins and the kernel puts the
/// region back before each preview and on a cancelled gesture; no gesture, no restore.
func panelResizeKeepsItsOrigin(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.animationDurationMs = 0
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(914, x: 330_000)
    let fixture = RegionKernelFixture(monitors: [display], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7]
    let record = SelfTest.record(
        windowID: WindowId(9_940_001),
        pid: 993_005,
        ownerName: "kitty",
        title: "overflow-panel",
        classification: .tiled,
        frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
    )
    SelfTest.update(record, offScreen: false)
    SelfTest.update(record, space: 7)
    fixture.register(record)
    fixture.newcomer(record)
    controller.setPanel(.on)
    test.check(controller.panelSelectedWindow() == record.windowID, "fixture: the panel shows the window")
    let dockWidth = controller.panelWidth(for: display)

    fixture.beginResize(record.windowID)
    SelfTest.update(
        record, frame: Box(x: record.frame.x, y: record.frame.y, width: dockWidth + 120, height: record.frame.height))
    fixture.region.resizePreviewed(record.windowID)
    let previewed = controller.panelWidth(for: display)
    test.check(previewed > dockWidth, "a preview of the user's resize widens the dock")
    fixture.cancelContext(on: display.id)
    test.check(controller.panelWidth(for: display) == dockWidth, "a cancelled gesture puts the width back")

    SelfTest.update(
        record, frame: Box(x: record.frame.x, y: record.frame.y, width: dockWidth + 120, height: record.frame.height))
    fixture.region.resizePreviewed(record.windowID)
    let unbegun = controller.panelWidth(for: display)
    fixture.cancelContext(on: display.id)
    test.check(unbegun > dockWidth && controller.panelWidth(for: display) == unbegun,
          "without a begun gesture there is no origin to restore")
}

/// The kernel archives the owner's context state untouched and hands it back on install:
/// a dock archived on its monitor returns with its width, a context of another monitor
/// brings no dock and no width.
func panelContextRoundTrips(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.animationDurationMs = 0
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(915, x: 340_000)
    let other = SelfTest.isolatedDisplay(916, x: 350_000)
    let fixture = RegionKernelFixture(monitors: [display, other], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7, other.id: 7]
    let record = SelfTest.record(
        windowID: WindowId(9_950_001),
        pid: 993_006,
        ownerName: "kitty",
        title: "overflow-panel",
        classification: .tiled,
        frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
    )
    SelfTest.update(record, offScreen: false)
    SelfTest.update(record, space: 7)
    fixture.register(record)
    fixture.newcomer(record)
    controller.setPanel(.on)
    let width = controller.panelWidth(for: display)
    fixture.setRegionWidth(width + 100, for: display)

    let archived = fixture.archiveContext(of: display.id)
    controller.setPanel(.off)
    controller.clearPanel()
    test.check(controller.panel == nil, "fixture: the dock is gone")
    fixture.restoreContext(archived, on: display.id)
    test.check(controller.panel?.open == true && controller.panel?.windows[0] == record.windowID
          && controller.panelWidth(for: display) == width + 100,
          "the archived context brings the open dock and its width back")

    let bare = fixture.archiveContext(of: other.id)
    fixture.restoreContext(bare, on: display.id)
    test.check(controller.panel == nil && controller.panelWidth(for: display) != width + 100,
          "a context archived on another monitor carries neither dock nor width")
}

/// The `panel` command and the edge button reach the owner as `setPanel` and `cyclePanel`; the
/// kernel's observers hear every change, and a cycle on one slot selects nothing.
func panelCommandsThroughThePlugin(_ test: inout SelfTest) {
    func config(_ slots: Int) -> PanelTestConfig {
        var config = PanelTestConfig()
        config.animationDurationMs = 0
        config.panel.apps = (0..<slots).map { _ in
            PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        }
        return config
    }
    func dock(_ fixture: RegionKernelFixture, _ ids: [WindowId]) {
        for id in ids {
            let record = SelfTest.record(
                windowID: id,
                pid: 993_007,
                ownerName: "kitty",
                title: "overflow-panel",
                classification: .tiled,
                frame: Box(x: 320_100, y: 100, width: 300, height: 300)
            )
            SelfTest.update(record, offScreen: false)
            SelfTest.update(record, space: 7)
            fixture.newcomer(record)
        }
    }
    func context(_ fixture: RegionKernelFixture, _ config: PanelTestConfig) -> PluginContext {
        PluginContext(
            config: config.core, host: fixture.host, settings: config.file.pluginSettings(for: "panel"),
            stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        )
    }
    func answer(_ feature: Feature, _ word: String) -> Ipc.Response {
        Feature.commands[0].run(feature, [word])
    }
    let command = Feature.commands[0]
    test.check(
        command.name == "panel" && command.arguments == .oneWord(missing: "toggle")
            && command.usage == "panel <toggle|on|off|next|prev>",
        "the panel command is `panel <toggle|on|off|next|prev>`, at most one word, toggle when none"
    )
    let display = SelfTest.isolatedDisplay(917, x: 320_000)
    let fixture = RegionKernelFixture(monitors: [display], config: config(2).core)
    let feature = fixture.construct { Feature(context: context(fixture, config(2))) }
    guard let controller = feature.controller else {
        test.check(false, "fixture: the plugin holds the region")
        return
    }
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7]
    dock(fixture, [WindowId(9_960_001), WindowId(9_960_002)])
    var changes = 0
    fixture.regionChanged.add { changes += 1 }
    test.check(controller.panel?.open != true, "fixture: the dock is closed")
    test.check(answer(feature, "toggle").ok, "toggle answers success")
    test.check(controller.panel?.open == true && changes > 0, "a toggle opens the dock and tells the observers")
    let before = changes
    test.check(
        answer(feature, "next").ok
            && answer(feature, "bogus").error == "panel: expected toggle|on|off|next|prev, got `bogus`",
        "next answers success and a word the command does not know is refused"
    )
    test.check(
        controller.panel?.selected == 1 && controller.panelSelectedWindow() == WindowId(9_960_002) && changes > before,
        "a cycle selects the next docked window and tells the observers"
    )
    test.check(answer(feature, "off").ok && controller.panel?.open == false, "off closes it")

    let singleFixture = RegionKernelFixture(monitors: [display], config: config(1).core)
    let single = singleFixture.construct { Feature(context: context(singleFixture, config(1))) }
    guard let singleController = single.controller else {
        test.check(false, "fixture: the plugin holds the single-slot region")
        return
    }
    singleFixture.activeSpaceID = 7
    singleFixture.spaceOfDisplay = [display.id: 7]
    dock(singleFixture, [WindowId(9_960_003)])
    test.check(answer(single, "toggle").ok && answer(single, "prev").ok, "a single-slot dock accepts a cycle")
    test.check(
        singleController.panel?.selected == 0 && singleController.panelSelectedWindow() == WindowId(9_960_003),
        "a cycle on one slot keeps its window selected"
    )
}

func panelSlideCoverGeometry(_ test: inout SelfTest) {
    let workArea = Box(x: 0, y: 0, width: 1000, height: 800)
    test.check(
        test.near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: nil).width, 1000),
        "closed dock keeps the full work-area cover"
    )
    test.check(
        test.near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).width, 742)
            && test.near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).x, 0),
        "open dock clamps the cover's right edge to the dock's left edge"
    )
    test.check(
        test.near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 50).width, 1000),
        "floored dock width keeps the full work-area cover"
    )
    let offset = Box(x: 100, y: 20, width: 1000, height: 800)
    test.check(
        test.near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).width, 742)
            && test.near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).x, 100)
            && test.near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).y, 20),
        "offset monitors keep their origin; only the width shrinks"
    )
}

func panelFrameGeometry(_ test: inout SelfTest) {
    let frame = PanelController.panelFrame(
        workArea: Box(x: 100, y: 20, width: 1000, height: 800),
        outerGap: 8,
        width: 420
    )
    test.check(
        test.near(frame.x, 100 + 1000 - 8 - 420) && test.near(frame.y, 28)
            && test.near(frame.width, 420) && test.near(frame.height, 784),
        "panel frame docks against the inset right edge at full inset height"
    )
    let degenerate = PanelController.panelFrame(
        workArea: Box(x: 0, y: 0, width: 100, height: 100),
        outerGap: 60,
        width: 420
    )
    test.check(degenerate.height >= 1, "panel frame keeps a positive height on tiny work areas")
}

func panelWidthFractionRules(_ test: inout SelfTest) {
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0.25, absolute: 420),
            378
        ),
        "fraction width is one quarter of the work area"
    )
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0, absolute: 420),
            420
        ),
        "zero fraction selects the absolute width"
    )
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 500, fraction: 0.25, absolute: 420),
            160
        ),
        "tiny screens clamp to the minimum usable dock width"
    )
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 5000, fraction: 0.6, absolute: 420),
            3000
        ),
        "wide screens respect the configured fraction up to the clamp"
    )
}

func panelConfiguredWidthRules(_ test: inout SelfTest) {
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 4096),
            PanelController.clampedPanelWidth(4096, workAreaWidth: 1920)
        ),
        "an absolute width wider than the work area answers the drag band"
    )
    test.check(
        test.near(
            PanelController.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 300),
            300
        ),
        "an absolute width inside the drag band answers itself"
    )
}

func panelTilingReservation(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    let other = MonitorInfo(
        id: 2,
        workArea: Box(x: 1000, y: 0, width: 800, height: 800),
        frame: Box(x: 1000, y: 0, width: 800, height: 800)
    )
    var config = PanelTestConfig()
    config.visibleColumns = 2
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor, other], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.register(
        SelfTest.record(
            windowID: WindowId(1),
            pid: 111,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
    )
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(1)], in: workspace, policy: fixture.modelPolicy())

    let plain = fixture.tilingArea(for: monitor)
    test.check(
        test.near(plain.width, 1000 - 16) && test.near(plain.x, 8),
        "vacant dock reserves nothing"
    )

    controller.panel = PanelState(windows: [0: WindowId(99)], selected: 0, open: false)
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16),
        "closed dock reserves nothing"
    )
    test.check(
        controller.slideCoverRegion(for: monitor) == nil,
        "a closed dock needs no slide cover"
    )

    controller.panel?.open = true
    let reserved = fixture.tilingArea(for: monitor)
    test.check(
        test.near(reserved.width, 1000 - 16 - 300 - 8) && test.near(reserved.x, 8),
        "open dock subtracts panel width + inner gap from the tiling area"
    )
    test.check(
        test.near(fixture.tilingArea(for: other).width, 800 - 16),
        "only the dock-owning monitor reserves"
    )
    test.check(
        controller.slideCoverRegion(for: monitor).map { test.near($0.x + $0.width, controller.panelFrame(for: monitor).x) } == true,
        "open dock's slide cover ends at the dock frame's left edge"
    )
    test.check(
        controller.slideCoverRegion(for: other) == nil,
        "only the dock-owning monitor has a slide cover"
    )

    let single = fixture.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(1)]
    test.check(
        single != nil && test.near(single!.width, reserved.width) && test.near(single!.height, reserved.height),
        "a single window fills the narrowed tiling area exactly"
    )

    controller.panelWindowDestroyed(WindowId(99))
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "destroying the shown docked window while open keeps the reservation (recovery holds it)"
    )
    test.check(
        controller.panel?.open == true && controller.panelContentSince != nil,
        "destroy-while-open leaves the dock open with recovery in flight"
    )
    controller.panelRecoverySweep(now: (controller.panelContentSince ?? 0) + 16)
    test.check(
        controller.panel?.open != true,
        "the give-up sweep closes the dock once the recovery timeout passes"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16),
        "the give-up sweep releases the tiling area back to full width"
    )
}

func panelContentRecovery(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    func vivaldi(_ id: WindowId, frame: Box) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: frame
        )
    }
    fixture.register(vivaldi(WindowId(10), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(controller.setPanel(.on), "fixture docks and opens the panel")
    test.check(controller.panelSelectedWindow() == WindowId(10), "fixture baseline: the shown slot holds a window")

    controller.panelWindowDestroyed(WindowId(10))
    test.check(
        controller.panel?.open == true && controller.panelContentSince != nil,
        "destroy of the shown window while open keeps the dock open with recovery in flight"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "the reservation holds while recovery is in flight"
    )

    let replacement = vivaldi(WindowId(12), frame: Box(x: 100, y: 100, width: 300, height: 400))
    fixture.register(replacement)
    test.check(controller.adoptPanel(replacement), "a new matching record docks into the vacant shown slot")
    test.check(
        controller.panelContentSince == nil && controller.panelSelectedWindow() == WindowId(12),
        "adoption clears the recovery and becomes the shown dock content"
    )

    controller.setPanel(.off)
    fixture.unregister(WindowId(12))
    controller.panelWindowDestroyed(WindowId(12))
    test.check(
        controller.panelContentSince == nil && controller.panel?.open != true,
        "destroy while closed starts no recovery (the dock stays closed)"
    )
    test.check(controller.panelSelectedWindow() == nil, "destroy while closed frees the slot")

    fixture.register(vivaldi(WindowId(14), frame: Box(x: 999, y: 799, width: 300, height: 784)))
    test.check(controller.setPanel(.on), "fixture re-opens the dock")
    test.check(controller.panelSelectedWindow() == WindowId(14), "fixture baseline: the re-opened dock holds content")
    controller.panelContentSince = CFAbsoluteTimeGetCurrent()
    controller.panelRefillDueNow()
    test.check(
        controller.panelContentSince == nil && controller.panelLaunchPending == false,
        "a refill firing on an occupied shown slot clears the recovery and launches nothing"
    )

    controller.panelWindowDestroyed(WindowId(14))
    let since = controller.panelContentSince ?? 0
    controller.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout - 1)
    test.check(
        controller.panel?.open == true && controller.panelContentSince != nil,
        "the give-up sweep is a no-op before the recovery timeout"
    )
    controller.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout)
    test.check(
        controller.panel?.open != true,
        "the give-up sweep closes the dock at the recovery timeout"
    )
    test.check(
        controller.panelContentSince == nil && controller.panelLaunchPending == false,
        "the give-up sweep clears the recovery and launch flags"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16),
        "the given-up dock releases the tiling area back to full width"
    )

    test.check(
        test.near(PanelController.panelRefillDelay(appRunning: true), 1.5)
            && test.near(PanelController.panelRefillDelay(appRunning: false), 5.0),
        "refill delay is 1.5s with the app running and 5.0s after a quit or update"
    )

    var twoSlot = config
    twoSlot.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: ""),
        PanelApp(
            bundleIdentifier: "net.kovidgoyal.kitty", ownerName: "kitty", titleContains: "overflow-panel",
            launchArgument: ""
        ),
    ]
    let twoFixture = RegionKernelFixture(monitors: [monitor], config: twoSlot.core)
    let twoController = panel(twoFixture, settings: twoSlot.panel)
    twoController.panel = PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
    twoController.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
    twoController.cyclePanel(1)
    test.check(
        twoController.panel?.selected == 1 && twoController.panelContentSince != nil && twoController.panelLaunchPending,
        "cycling onto a vacant slot while open starts recovery"
    )

    fixture.unregister(WindowId(10))
    fixture.unregister(WindowId(14))
    fixture.register(vivaldi(WindowId(16), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(controller.setPanel(.on), "fixture re-opens the dock for the ghost sweep")
    test.check(controller.panelSelectedWindow() == WindowId(16), "fixture baseline: the re-opened dock holds the sweep subject")
    controller.sweepDeadPanelWindows(alive: [:])
    test.check(
        controller.panel?.open == true && controller.panelContentSince != nil && controller.panelSelectedWindow() == nil,
        "the ghost sweep frees a dead shown window into recovery while the dock stays open"
    )
    let resurrected = vivaldi(WindowId(17), frame: Box(x: 100, y: 100, width: 300, height: 400))
    fixture.register(resurrected)
    test.check(controller.adoptPanel(resurrected), "a replacement docks into the swept slot")
    controller.sweepDeadPanelWindows(alive: [WindowId(17): Box(x: 0, y: 0, width: 300, height: 800)])
    test.check(
        controller.panelSelectedWindow() == WindowId(17),
        "the ghost sweep keeps a window the server still lists"
    )
}

func panelRefillSurvivesDisplayRebuild(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    func dockWindow(_ id: WindowId, frame: Box) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: frame
        )
    }
    func display(_ id: MonitorId, x: Double, width: Double = 1000, height: Double = 800) -> MonitorInfo {
        MonitorInfo(
            id: id,
            workArea: Box(x: x, y: 0, width: width, height: height),
            frame: Box(x: x, y: 0, width: width, height: height)
        )
    }
    var timers: [RecordingDeadlines] = []
    func kernel(_ display: MonitorInfo) -> (fixture: RegionKernelFixture, controller: PanelController, deadlines: RecordingDeadlines) {
        let made = panelTimedFixture(monitors: [display], config: config)
        timers.append(made.deadlines)
        return made
    }
    func fireRefillTimers() {
        for timer in timers { timer.fireAll() }
    }

    let firstMade = kernel(display(921, x: 300_000))
    let firstFixture = firstMade.fixture
    let firstController = firstMade.controller
    let engineTimers = firstMade.deadlines
    firstController.panelRefillDelayOverride = 0
    firstFixture.register(dockWindow(WindowId(10), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(firstController.setPanel(.on), "fixture docks and opens the dock for the rebuild")
    firstController.panelWindowDestroyed(WindowId(10))
    firstController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(
        firstController.panel?.open == true && firstController.panelContentSince != nil,
        "fixture: the destroyed dock window starts recovery with its refill pending"
    )
    test.check(engineTimers.armedDelays.last == 0, "fixture: the refill waits the test's zero delay")
    _ = firstFixture.updateDisplayContexts(to: [display(921, x: 300_000, width: 1200, height: 900)])
    fireRefillTimers()
    test.check(
        firstController.panelLaunchPending,
        "a display rebuild that keeps the dock's display keeps the pending refill"
    )
    let replacement = dockWindow(WindowId(11), frame: Box(x: 100, y: 100, width: 300, height: 400))
    firstFixture.register(replacement)
    let claimed = firstController.adoptPanelWindowsIfVacant()
    test.check(
        claimed && firstController.panel?.open == true && firstController.panelSelectedWindow() == replacement.windowID,
        "the refill docks its window into the rebuilt slot"
    )

    let spaceEngineMade = kernel(display(925, x: 600_000))
    let spaceEngineFixture = spaceEngineMade.fixture
    let spaceEngineController = spaceEngineMade.controller
    let spaceTimers = spaceEngineMade.deadlines
    spaceEngineController.panelRefillDelayOverride = 0.05
    spaceEngineFixture.activeSpaceID = 7
    spaceEngineFixture.spaceOfDisplay = [925: 7]
    spaceEngineFixture.commitSpaceChange(to: 8, on: 925)
    spaceEngineFixture.register(dockWindow(WindowId(40), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(spaceEngineController.setPanel(.on), "fixture docks and opens the dock in Space 8")
    spaceEngineController.panelWindowDestroyed(WindowId(40))
    spaceEngineController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(spaceEngineController.panelContentSince != nil, "fixture: the dock starts recovery before leaving Space 8")
    test.check(spaceTimers.armedDelays.last == 0.05, "fixture: the refill waits the test's short delay")
    let armedBeforeAway = spaceTimers.armedDelays.count
    spaceEngineFixture.commitSpaceChange(to: 7, on: 925)
    fireRefillTimers()
    test.check(
        spaceTimers.armedDelays.count == armedBeforeAway + 1 && spaceEngineController.panelRefillDeadline != nil,
        "a fire while the dock's Space is away re-arms the deadline"
    )
    test.check(
        spaceEngineController.panelContentSince != nil && !spaceEngineController.panelLaunchPending
            && spaceEngineController.panelLaunchAttempts == 0,
        "a fire while the dock's Space is away launches nothing"
    )
    spaceEngineFixture.commitSpaceChange(to: 8, on: 925)
    fireRefillTimers()
    test.check(
        spaceEngineController.panelLaunchPending && spaceEngineController.panelLaunchAttempts == 1,
        "a native Space switch on the dock's display refills after returning inside the deadline"
    )
    let spaceReplacement = dockWindow(WindowId(41), frame: Box(x: 100, y: 100, width: 300, height: 400))
    spaceEngineFixture.register(spaceReplacement)
    let spaceClaimed = spaceEngineController.adoptPanelWindowsIfVacant()
    test.check(
        spaceClaimed && spaceEngineController.panel?.open == true
            && spaceEngineController.panelSelectedWindow() == spaceReplacement.windowID,
        "the refill after a Space switch docks its window"
    )

    let awayPastMade = kernel(display(926, x: 700_000))
    let awayPastFixture = awayPastMade.fixture
    let awayPastController = awayPastMade.controller
    let awayTimers = awayPastMade.deadlines
    awayPastController.panelRefillDelayOverride = 0.05
    awayPastFixture.activeSpaceID = 7
    awayPastFixture.spaceOfDisplay = [926: 7]
    awayPastFixture.commitSpaceChange(to: 8, on: 926)
    awayPastFixture.register(dockWindow(WindowId(45), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(awayPastController.setPanel(.on), "fixture docks and opens the dock in Space 8 for the deadline case")
    awayPastController.panelWindowDestroyed(WindowId(45))
    awayPastController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    awayPastFixture.commitSpaceChange(to: 7, on: 926)
    awayPastController.panelContentSince = CFAbsoluteTimeGetCurrent() - PanelController.panelRecoveryTimeout - 1
    let armedBeforePast = awayTimers.armedDelays.count
    fireRefillTimers()
    test.check(
        awayPastController.panelContentSince != nil,
        "a fire past the deadline keeps the stamp for the sweep"
    )
    test.check(
        awayTimers.armedDelays.count == armedBeforePast,
        "a fire past the deadline arms nothing"
    )
    test.check(
        awayPastController.panelRefillDeadline == nil,
        "the away re-arm stops at the deadline"
    )
    awayPastFixture.commitSpaceChange(to: 8, on: 926)
    awayPastController.panelRecoverySweep(now: (awayPastController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
    test.check(
        awayPastController.panel?.open != true && !awayPastController.panelLaunchPending,
        "the sweep closes the dock that returned past the deadline"
    )

    let lostMade = kernel((display(922, x: 400_000)))
    let lostFixture = lostMade.fixture
    let lostController = lostMade.controller
    lostController.panelRefillDelayOverride = 0
    lostFixture.register(dockWindow(WindowId(20), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    lostController.panel = PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
    lostController.panelWindowDestroyed(WindowId(20))
    lostController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(lostController.panelContentSince != nil, "fixture: the second dock starts recovery")
    _ = lostFixture.updateDisplayContexts(to: [display(923, x: 401_000)])
    fireRefillTimers()
    test.check(
        !lostController.panelLaunchPending,
        "a display rebuild that moves the dock to another display does not refill"
    )
    lostController.panelRecoverySweep(now: (lostController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
    test.check(
        lostController.panel?.open != true,
        "the dock whose display disappeared still gives up at the recovery timeout"
    )

    let steadyMade = kernel((display(924, x: 500_000)))
    let steadyFixture = steadyMade.fixture
    let steadyController = steadyMade.controller
    steadyController.panelRefillDelayOverride = 0
    steadyFixture.register(dockWindow(WindowId(30), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    steadyController.panel = PanelState(windows: [0: WindowId(30)], selected: 0, open: true)
    _ = steadyFixture.updateDisplayContexts(to: [display(924, x: 500_000, width: 1200, height: 900)])
    fireRefillTimers()
    test.check(
        steadyController.panel?.open == true && steadyController.panel?.windows[0] == WindowId(30)
            && steadyController.panelContentSince == nil && !steadyController.panelLaunchPending,
        "a display rebuild with no dock recovery pending leaves the dock untouched"
    )

    let clearedMade = kernel((display(927, x: 800_000)))
    let clearedFixture = clearedMade.fixture
    let clearedController = clearedMade.controller
    clearedController.panelRefillDelayOverride = 0
    clearedFixture.register(dockWindow(WindowId(50), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(clearedController.setPanel(.on), "fixture docks and opens the dock for the cleared-recovery case")
    clearedController.panelWindowDestroyed(WindowId(50))
    clearedController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    clearedController.panelContentSince = nil
    fireRefillTimers()
    test.check(
        !clearedController.panelLaunchPending && clearedController.panel?.windows[0] == nil && clearedController.panelLaunchAttempts == 0,
        "a refill after the recovery was cleared launches nothing"
    )

    let twiceMade = kernel((display(928, x: 900_000)))
    let twiceFixture = twiceMade.fixture
    let twiceController = twiceMade.controller
    twiceController.panelRefillDelayOverride = 0
    twiceFixture.register(dockWindow(WindowId(60), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(twiceController.setPanel(.on), "fixture docks and opens the dock for the two-destroy case")
    twiceController.panelWindowDestroyed(WindowId(60))
    twiceFixture.register(dockWindow(WindowId(61), frame: Box(x: 660, y: 8, width: 332, height: 784)))
    twiceController.panel?.windows[0] = WindowId(61)
    twiceController.panelWindowDestroyed(WindowId(61))
    twiceController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    let launchesBefore = twiceController.panelLaunchAttempts
    fireRefillTimers()
    test.check(
        twiceController.panelLaunchAttempts == launchesBefore + 1 && twiceController.panelLaunchPending,
        "two destroys arm one refill and launch once"
    )
}

func panelRefillFiresAfterTheProductionDelay(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let monitor = SelfTest.isolatedDisplay(925, x: 160_000)
    let timed = panelTimedFixture(monitors: [monitor], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    controller.panelAppIsRunning = { _ in true }
    let pid: pid_t = 111
    let id: WindowId = 999_731
    let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)
    defer {
        fixture.forgetWrites(pid: pid)
        SelfTest.retireFocusLane(for: pid)
    }

    controller.panelWindowDestroyed(id)
    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(
        controller.panelContentSince != nil && !controller.panelLaunchPending,
        "fixture: the destroyed shown window arms the production-delay refill"
    )
    test.check(
        timed.deadlines.armedDelays.last == PanelController.panelRefillDelay(appRunning: true),
        "fixture: the refill waits the production delay of a running app"
    )
    timed.deadlines.fireAll()
    test.check(
        controller.panelLaunchPending,
        "the production refill delay reaches the launch wait when it fires"
    )
}

func panelSweepReadsTheWindowServerThroughTheSeam(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let monitor = SelfTest.isolatedDisplay(926, x: 170_000)
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    let pid: pid_t = 999_800
    let id: WindowId = 999_801
    let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)
    fixture.readWindowServerFrames = { ids in
        ids.reduce(into: [WindowId: Box]()) { frames, window in
            frames[window] = record.frame
        }
    }
    defer {
        fixture.readWindowServerFrames = SelfTest.liveWindowServerFrames
        fixture.forgetWrites(pid: pid)
        SelfTest.retireFocusLane(for: pid)
    }

    controller.sweepDeadPanelWindows()
    test.check(
        controller.panel?.windows[0] == id && fixture.record(id) != nil,
        "the dead-window sweep keeps a window the engine's window-server seam lists"
    )
    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
}

func panelSpuriousDestroyKeepsTheLiveWindow(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let monitor = SelfTest.isolatedDisplay(960, x: 120_000)
    let timed = panelTimedFixture(monitors: [monitor], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    let pid: pid_t = 999_600
    let id: WindowId = 999_601
    let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)

    fixture.readWindowServerFrames = { ids in
        ids.reduce(into: [WindowId: Box]()) { frames, window in
            frames[window] = record.frame
        }
    }
    let lock = NSLock()
    var writes: [WindowId] = []
    func written() -> [WindowId] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }
    fixture.onWrite = { _, record, _ in
        lock.lock()
        defer { lock.unlock() }
        writes.append(record.windowID)
        return true
    }
    fixture.probeFrames = { _ in [:] }
    defer {
        fixture.onWrite = nil
        fixture.probeFrames = nil
        fixture.forgetWrites(pid: pid)
        SelfTest.retireFocusLane(for: pid)
    }

    let applied = Box(x: 700, y: 8, width: 300, height: 784)
    fixture.noteAppliedFrame(applied, of: id)
    fixture.gaveUpWrites.insert(id)
    controller.panelWindowDied(id)
    test.check(
        fixture.record(id) != nil,
        "a spurious destroy keeps the live dock window's record"
    )
    test.check(
        controller.panel?.windows[0] == id,
        "a spurious destroy keeps the live id in its slot"
    )
    test.check(
        fixture.lastAppliedFrame(of: id) == applied,
        "a spurious destroy keeps the applied-frame memo"
    )
    test.check(timed.deadlines.armedDelays.isEmpty,
          "a destroy the live list overrules at once arms no grace")
    test.check(
        fixture.gaveUpWrites.contains(id) && fixture.record(id) != nil
            && controller.panel?.windows[0] == id,
        "a spurious destroy keeps the give-up with the live record and slot"
    )
    controller.togglePanelMaximize()
    let writeDeadline = Date().addingTimeInterval(2)
    while Date() < writeDeadline, written().isEmpty || fixture.gaveUpWrites.contains(id) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    test.check(
        written().contains(id) && !fixture.gaveUpWrites.contains(id),
        "a maximize write in the spurious-destroy gap reaches the kernel and reports its success"
    )

    fixture.gaveUpWrites.insert(id)
    let memoBeforeGrace = fixture.lastAppliedFrame(of: id)
    fixture.readWindowServerFrames = { _ in [:] }
    controller.panelWindowDied(id)
    fixture.readWindowServerFrames = { ids in
        ids.reduce(into: [WindowId: Box]()) { frames, window in
            frames[window] = record.frame
        }
    }
    test.check(timed.deadlines.armedDelays.last == PanelController.panelDestroyGrace,
          "fixture: a destroy the live list does not overrule waits one grace")
    var probes = 0
    let liveList = fixture.readWindowServerFrames
    fixture.readWindowServerFrames = { ids in
        probes += 1
        return liveList(ids)
    }
    timed.deadlines.fireAll()
    test.check(probes == 1, "the grace asks the window server once when it fires")
    test.check(
        fixture.record(id) != nil && controller.panel?.windows[0] == id,
        "a grace overruled by the live list keeps the record and the slot"
    )
    test.check(
        fixture.lastAppliedFrame(of: id) == memoBeforeGrace && fixture.gaveUpWrites.contains(id),
        "a grace overruled by the live list keeps the memo and the give-up"
    )
    test.check(
        controller.panelContentSince == nil,
        "a grace overruled by the live list arms no refill"
    )

    fixture.readWindowServerFrames = { _ in [:] }
    fixture.gaveUpWrites.insert(id)
    let armedBeforeNotice = timed.deadlines.armedDelays.count
    controller.panelWindowDied(id)
    controller.panelWindowDied(id)
    test.check(
        timed.deadlines.armedDelays.count == armedBeforeNotice + 1,
        "a second destroy notice for the same window arms no second grace"
    )
    timed.deadlines.fireAll()
    test.check(
        fixture.record(id) == nil && controller.panel?.windows[0] == nil,
        "a real destroy still forgets the record and frees the slot"
    )
    test.check(
        fixture.lastAppliedFrame(of: id) == nil,
        "a real destroy still drops the applied-frame memo"
    )
    test.check(
        !fixture.gaveUpWrites.contains(id),
        "a real destroy still drops the give-up with the record"
    )

    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
}

/// The plugin's stop ends the dock's deadlines: a refill that fired after it would launch the
/// slot's app with nobody left to manage its window, and a destroy grace would forget a window
/// of a dock that is gone.
func panelStopDropsItsDeadlines(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let monitor = SelfTest.isolatedDisplay(962, x: 140_000)
    let timed = panelTimedFixture(monitors: [monitor], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    controller.panelAppIsRunning = { _ in true }
    var launched = 0
    controller.panelLaunch = { _, _ in launched += 1 }
    let pid: pid_t = 999_710
    let id: WindowId = 999_711
    let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)
    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    controller.panelRefillDelayOverride = 0
    defer {
        fixture.forgetWrites(pid: pid)
        SelfTest.retireFocusLane(for: pid)
    }

    controller.panelWindowDestroyed(id)
    test.check(
        controller.panelContentSince != nil && controller.panelRefillDeadline != nil,
        "fixture: the destroyed shown window arms a refill deadline"
    )
    controller.panelLastLaunchAt[0] = 0
    controller.stop()
    test.check(controller.panelRefillDeadline == nil && controller.panelDestroyGraces.isEmpty,
        "the stop ends the refill wait and every destroy grace")
    timed.deadlines.fireAll()
    test.check(launched == 0, "no deadline of the stopped dock launches an app")
}

func panelCloseDropsThePendingRefill(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let monitor = SelfTest.isolatedDisplay(961, x: 140_000)
    let timed = panelTimedFixture(monitors: [monitor], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in }
    let pid: pid_t = 999_700
    let id: WindowId = 999_701
    let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)
    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    controller.panelRefillDelayOverride = 0
    defer {
        fixture.forgetWrites(pid: pid)
        SelfTest.retireFocusLane(for: pid)
    }

    controller.panelWindowDestroyed(id)
    test.check(
        controller.panelContentSince != nil && controller.panelRefillDeadline != nil,
        "fixture: the destroyed shown window arms a refill deadline"
    )
    controller.setPanel(.toggle)
    test.check(
        controller.panel?.open != true && controller.panelContentSince == nil,
        "closing the dock clears the refill stamp the deadline waits on"
    )
    test.check(controller.panelRefillDeadline == nil, "closing the dock ends the refill wait")
    let attempts = controller.panelLaunchAttempts
    timed.deadlines.fireAll()
    test.check(
        controller.panelRefillDeadline == nil && controller.panelLaunchAttempts == attempts,
        "nothing launches for the closed dock"
    )
}

/// The refill fills the slot that was lost, not the slot selected when it fires.
func panelRefillFillsTheLostSlot(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(918, x: 540_000)
    let timed = panelTimedFixture(monitors: [display], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    controller.panelLaunch = { _, _ in }
    func window(_ id: WindowId) -> WindowRecord {
        let record = SelfTest.record(
            windowID: id, pid: 993_007,
            ownerName: "kitty", title: "overflow-panel", classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        return record
    }
    let first = window(WindowId(9_960_001))
    let second = window(WindowId(9_960_002))
    fixture.register(first)
    fixture.register(second)
    test.check(controller.setPanel(.on), "fixture: the dock opens with a window")
    test.check(
        controller.panel?.windows == [0: first.windowID, 1: second.windowID],
        "fixture: both slots hold a window"
    )
    controller.panelWindowDestroyed(first.windowID)
    controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    controller.cyclePanel(1)
    test.check(controller.panelSelectedWindow() == second.windowID, "fixture: the user selects the intact slot")
    let attempts = controller.panelLaunchAttempts
    timed.deadlines.fireAll()
    test.check(
        controller.panelLaunchAttempts == attempts + 1,
        "the refill launches for the lost slot while another is selected"
    )
}

/// A title wait ends with the window that began it: the kernel forgets the window, the
/// grace is cancelled, and a window that reuses the id gets a grace of its own.
func panelTitleWaitEndsWithTheWindow(_ test: inout SelfTest) {
    var config = PanelTestConfig()
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    ]
    let display = SelfTest.isolatedDisplay(917, x: 520_000)
    let timed = panelTimedFixture(monitors: [display], config: config)
    let fixture = timed.fixture
    let controller = timed.controller
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [display.id: 7]
    let id = WindowId(9_950_001)
    func titleless() -> WindowRecord {
        let record = SelfTest.record(
            windowID: id, pid: 993_006,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        SelfTest.update(record, offScreen: false)
        return record
    }
    let first = titleless()
    fixture.register(first)
    fixture.newcomer(first, titleKnown: false)
    test.check(
        fixture.regionHolds(id) && timed.deadlines.armedDelays == [PanelController.panelTitleGraceSeconds],
        "fixture: the first window waits for its title on the kernel's one grace"
    )
    fixture.forget(id)
    test.check(
        !fixture.regionHolds(id) && timed.deadlines.cancelledCount == 1,
        "forgetting the window ends its wait and cancels its grace"
    )
    let second = titleless()
    fixture.register(second)
    fixture.newcomer(second, titleKnown: false)
    test.check(
        timed.deadlines.armedDelays.count == 2
            && timed.deadlines.armedDelays.last == PanelController.panelTitleGraceSeconds,
        "fixture: a window that reuses the id arms a grace of its own"
    )
    timed.deadlines.fireOldest()
    test.check(
        timed.deadlines.firedOrder == [1] && fixture.tiledAssignment(of: id) != nil && !controller.isPanelWindow(id),
        "the cancelled grace stays quiet and the live one ends the new wait"
    )
}

func panelLaunchThrottleYieldsToRecovery(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    func vivaldi(_ id: WindowId) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    }
    let reserved: Double = 1000 - 16 - 300 - 8

    let churnFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let churnController = panel(churnFixture, settings: config.panel)
    test.check(!churnController.ensurePanelWindow(), "cold slot: an owner-name-only slot with no launch on record starts nothing")
    churnController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(
        churnController.ensurePanelWindow(),
        "a second toggle inside the launch throttle is answered by the launch still starting, not re-issued"
    )

    var launchable = config
    launchable.panel.apps = [
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    ]
    let reopenFixture = RegionKernelFixture(monitors: [monitor], config: launchable.core)
    let reopenController = panel(reopenFixture, settings: launchable.panel)
    reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(reopenController.setPanel(.on), "fixture opens the dock on a slot with a launch in flight")
    reopenController.setPanel(.off)
    reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(reopenController.setPanel(.on), "fixture reopens the dock inside the throttle window")
    test.check(
        reopenController.panelSelectedWindow() == nil && reopenController.panelLaunchPending
            && reopenController.panelContentSince != nil,
        "a reopen inside the launch throttle arms recovery instead of leaving an open empty dock"
    )
    test.check(
        test.near(reopenFixture.tilingArea(for: monitor).width, reserved),
        "the reopened dock keeps its strip reserved while its launch is in flight"
    )

    let died = vivaldi(WindowId(40))
    reopenFixture.register(died)
    test.check(reopenController.adoptPanel(died), "fixture docks a window into the reopened dock")
    reopenController.panelWindowDestroyed(WindowId(40))
    reopenController.setPanel(.off)
    reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    reopenController.setPanel(.on)
    test.check(
        reopenController.panelSelectedWindow() == nil && reopenController.panelLaunchPending
            && reopenController.panelContentSince != nil,
        "a reopen after the launch's window died issues a new launch and keeps the give-up clock"
    )

    let refillFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let refillController = panel(refillFixture, settings: config.panel)
    refillFixture.register(vivaldi(WindowId(50)))
    test.check(refillController.setPanel(.on), "fixture docks and opens the dock")
    refillController.panelWindowDestroyed(WindowId(50))
    refillController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    refillController.panelRefillDueNow()
    test.check(
        refillController.panelLaunchPending && refillController.panelContentSince != nil,
        "a refill inside the launch throttle starts a launch and keeps the give-up clock"
    )
    test.check(
        test.near(refillFixture.tilingArea(for: monitor).width, reserved),
        "the vacant dock keeps its strip reserved while the refill waits for its window"
    )

    let replacement = vivaldi(WindowId(51))
    refillFixture.register(replacement)
    test.check(refillController.adoptPanel(replacement), "the refill's window docks into the vacant shown slot")
    test.check(
        refillController.panelContentSince == nil && !refillController.panelLaunchPending
            && refillController.panelSelectedWindow() == WindowId(51),
        "adoption resolves the recovery"
    )
    let written = refillFixture.lastAppliedFrame(of: WindowId(51))
    let dockFrame = refillController.panelFrame(for: monitor)
    test.check(
        written != nil && test.near(written!.x, dockFrame.x) && test.near(written!.width, dockFrame.width)
            && test.near(written!.height, dockFrame.height),
        "the refilled window is written to the dock strip"
    )
}

func panelLaunchThatCannotRefillGivesUp(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fullWidth: Double = 1000 - 16
    let reserved: Double = fullWidth - 300 - 8

    let openedFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let openedController = panel(openedFixture, settings: config.panel)
    openedController.setPanel(.on)
    test.check(
        openedController.panel?.open != true,
        "a slot whose launch cannot refill closes the dock in the same pass"
    )
    test.check(
        openedController.panelContentSince == nil && !openedController.panelLaunchPending,
        "the early give-up clears the recovery and the launch wait"
    )
    test.check(
        test.near(openedFixture.tilingArea(for: monitor).width, fullWidth),
        "the early give-up releases the strip without waiting for the timeout"
    )
    openedController.panelRecoverySweep(now: CFAbsoluteTimeGetCurrent() + 2)
    test.check(
        openedController.panel?.open != true && test.near(openedFixture.tilingArea(for: monitor).width, fullWidth),
        "one reconcile tick later the strip is still released"
    )

    let refilledFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let refilledController = panel(refilledFixture, settings: config.panel)
    refilledFixture.register(
        SelfTest.record(
            windowID: WindowId(30),
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    )
    test.check(refilledController.setPanel(.on), "fixture docks and opens the dock")
    refilledController.panelWindowDestroyed(WindowId(30))
    test.check(
        refilledController.panel?.open == true && refilledController.panelContentSince != nil,
        "fixture: the shown window died into recovery with a refill scheduled"
    )
    refilledController.panelRefillDueNow()
    test.check(
        refilledController.panel?.open != true && refilledController.panelContentSince == nil
            && test.near(refilledFixture.tilingArea(for: monitor).width, fullWidth),
        "a refill whose launch cannot run gives up instead of holding the strip"
    )

    var pendingConfig = config
    pendingConfig.panel.apps = [
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    ]
    let pendingFixture = RegionKernelFixture(monitors: [monitor], config: pendingConfig.core)
    let pendingController = panel(pendingFixture, settings: pendingConfig.panel)
    pendingController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    test.check(pendingController.setPanel(.on), "fixture opens the dock on a slot whose launch is in flight")
    test.check(
        pendingController.panel?.open == true && pendingController.panelLaunchPending,
        "a pending launch keeps the dock open while its window starts"
    )
    test.check(
        test.near(pendingFixture.tilingArea(for: monitor).width, reserved),
        "a pending launch keeps the strip reserved"
    )
    let since = pendingController.panelContentSince ?? 0
    pendingController.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout - 0.1)
    test.check(
        pendingController.panel?.open == true && pendingController.panelLaunchPending,
        "a pending launch is not given up before the recovery timeout"
    )
    pendingController.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout)
    test.check(
        pendingController.panel?.open != true && !pendingController.panelLaunchPending,
        "the timeout still closes a pending launch that never lands"
    )
}

func panelCloseBudgetStopsTheRelaunchLoop(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    ]
    func vivaldi(_ id: Int) -> WindowRecord {
        SelfTest.record(
            windowID: WindowId(id),
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    }
    func dock(_ fixture: RegionKernelFixture, _ controller: PanelController, _ id: Int) -> Bool {
        let record = vivaldi(id)
        fixture.register(record)
        return controller.adoptPanel(record)
    }
    let refill = PanelController.panelRefillDelay(appRunning: true)
    let budget = 3
    test.check(
        PanelController.panelCloseBudget == budget && PanelController.panelCloseSettle == 30,
        "the close budget is three closes and the settle window is 30 s"
    )

    var now: CFAbsoluteTime = 1000
    let loopFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let loopController = panel(loopFixture, settings: config.panel)
    let loopLaunches = PanelLaunchCounter()
    loopController.panelAppIsRunning = { _ in true }
    loopController.panelLaunch = { _, _ in loopLaunches.count += 1 }
    test.check(loopController.setPanel(.on), "fixture opens a vacant dock on a launchable slot")
    test.check(loopLaunches.count == 1, "the vacant dock's open launches once")
    for close in 1...budget {
        test.check(dock(loopFixture, loopController, 100 + close), "fixture docks the window for close \(close) of \(budget)")
        now += refill
        loopController.panelWindowDestroyed(WindowId(100 + close))
        if close < budget {
            test.check(
                loopController.panel?.open == true && loopController.panelContentSince != nil,
                "close \(close) of \(budget) keeps the dock open with recovery in flight"
            )
            loopController.panelRefillDueNow()
            test.check(
                loopLaunches.count == close + 1,
                "close \(close) of \(budget) relaunches (\(loopLaunches.count) launches)"
            )
        }
    }
    test.check(loopController.panel?.open != true, "close \(budget) closes the dock instead of relaunching")
    test.check(
        loopController.panelContentSince == nil && loopController.panelLaunchPending == false,
        "the tripped dock arms no recovery and no launch"
    )
    test.check(loopController.panelSelectedWindow() == nil, "the tripped dock keeps its slot vacant")
    test.check(
        test.near(loopFixture.tilingArea(for: monitor).width, 1000 - 16),
        "the tripped dock releases the tiling area back to full width"
    )
    test.check(
        loopLaunches.count == budget,
        "one open plus \(budget - 1) relaunches happen before the trip (\(loopLaunches.count) launches)"
    )
    let launchesAtTrip = loopLaunches.count
    loopController.panelRefillDueNow()
    test.check(
        loopLaunches.count == launchesAtTrip && loopController.panel?.open != true,
        "a refill tick after the trip launches nothing"
    )
    loopController.panelRecoverySweep(now: now + PanelController.panelRecoveryTimeout)
    test.check(
        loopLaunches.count == launchesAtTrip && loopController.panel?.open != true,
        "the give-up sweep after the trip launches nothing"
    )

    let beforeReopen = loopLaunches.count
    test.check(loopController.setPanel(.on), "panel on after a trip reopens the dock")
    test.check(
        loopController.panel?.open == true && loopLaunches.count == beforeReopen + 1,
        "the reopen launches exactly once (\(loopLaunches.count - beforeReopen) launches)"
    )
    test.check(dock(loopFixture, loopController, 200), "the reopened dock's window docks")
    now += refill
    loopController.panelWindowDestroyed(WindowId(200))
    test.check(
        loopController.panel?.open == true && loopController.panelContentSince != nil,
        "one close after a deliberate reopen keeps the dock"
    )
    loopController.panelRefillDueNow()
    test.check(
        loopLaunches.count == beforeReopen + 2,
        "one close after a deliberate reopen relaunches (\(loopLaunches.count - beforeReopen) launches)"
    )

    var settled: CFAbsoluteTime = 2000
    let spacedFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { settled })
    let spacedController = panel(spacedFixture, settings: config.panel)
    let spacedLaunches = PanelLaunchCounter()
    spacedController.panelAppIsRunning = { _ in true }
    spacedController.panelLaunch = { _, _ in spacedLaunches.count += 1 }
    test.check(spacedController.setPanel(.on), "fixture opens the dock for the spaced closes")
    for close in 1...budget {
        test.check(dock(spacedFixture, spacedController, 300 + close), "fixture docks the spaced window for close \(close)")
        settled += PanelController.panelCloseSettle
        spacedController.panelWindowDestroyed(WindowId(300 + close))
        test.check(spacedController.panel?.open == true, "a close after the settle interval keeps the dock open")
        spacedController.panelRefillDueNow()
        test.check(
            spacedLaunches.count == close + 1,
            "a close after the settle interval relaunches (\(spacedLaunches.count) launches)"
        )
    }

    var single: CFAbsoluteTime = 3000
    let onceFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { single })
    let onceController = panel(onceFixture, settings: config.panel)
    let onceLaunches = PanelLaunchCounter()
    var appRunning = true
    onceController.panelAppIsRunning = { _ in appRunning }
    onceController.panelLaunch = { _, _ in onceLaunches.count += 1 }
    test.check(onceController.setPanel(.on), "fixture opens the dock for the single close")
    test.check(dock(onceFixture, onceController, 400), "fixture docks the single-close window")
    single += refill
    onceController.panelWindowDestroyed(WindowId(400))
    test.check(
        onceController.panel?.open == true && onceController.panelContentSince != nil,
        "a single close keeps today's recovery"
    )
    onceController.panelRefillDueNow()
    test.check(onceLaunches.count == 2, "a single close still relaunches as today (\(onceLaunches.count) launches)")
    test.check(dock(onceFixture, onceController, 401), "the relaunched window docks")
    single += refill
    onceController.panelWindowDestroyed(WindowId(401))
    onceController.panelRefillDueNow()
    test.check(onceLaunches.count == 3, "the second close relaunches (\(onceLaunches.count) launches)")
    test.check(dock(onceFixture, onceController, 402), "the third window docks")
    appRunning = false
    single += PanelController.panelRefillDelay(appRunning: false)
    onceController.panelWindowDestroyed(WindowId(402))
    test.check(
        onceController.panel?.open == true && onceController.panelContentSince != nil,
        "an app relaunch keeps the dock recovery"
    )
    onceController.panelRefillDueNow()
    test.check(onceLaunches.count == 4, "an app relaunch relaunches (\(onceLaunches.count) launches)")
    appRunning = true
    test.check(dock(onceFixture, onceController, 403), "the app's restored window docks")
    single += refill
    onceController.panelWindowDestroyed(WindowId(403))
    test.check(
        onceController.panel?.open == true && onceController.panelContentSince != nil,
        "the first close after an app relaunch keeps the dock"
    )
    onceController.panelRefillDueNow()
    test.check(
        onceLaunches.count == 5,
        "the app relaunch reset the budget, so one more close relaunches (\(onceLaunches.count) launches)"
    )

    var shortNow: CFAbsoluteTime = 4000
    let shortFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { shortNow })
    let shortController = panel(shortFixture, settings: config.panel)
    let shortLaunches = PanelLaunchCounter()
    shortController.panelAppIsRunning = { _ in true }
    shortController.panelLaunch = { _, _ in shortLaunches.count += 1 }
    test.check(shortController.setPanel(.on), "fixture opens the dock for the short-lived windows")
    for close in 1...budget {
        test.check(dockBudgetWindow(shortFixture, shortController, 900 + close), "fixture docks short-lived window \(close)")
        shortNow += 10
        shortController.panelWindowDestroyed(WindowId(900 + close))
        if close < budget {
            test.check(
                shortController.panel?.open == true && shortController.panelContentSince != nil,
                "short-lived close \(close) keeps the dock open"
            )
            shortController.panelRefillDueNow()
            test.check(
                shortLaunches.count == close + 1,
                "short-lived close \(close) relaunches (\(shortLaunches.count) launches)"
            )
        }
    }
    test.check(
        shortController.panel?.open != true,
        "three closes of windows that lived 10 s each trip the budget"
    )
    let shortLaunchesAtTrip = shortLaunches.count
    shortController.panelRefillDueNow()
    shortController.panelRecoverySweep(now: shortNow + PanelController.panelRecoveryTimeout)
    test.check(
        shortLaunches.count == shortLaunchesAtTrip && shortController.panel?.open != true,
        "no relaunch after the short-lived closes trip the budget"
    )
}

func panelCloseBudgetIgnoresExpectedLossesAndQuits(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)

    var now: CFAbsoluteTime = 1000
    let expectedFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let expectedController = panel(expectedFixture, settings: config.panel)
    let expectedLaunches = PanelLaunchCounter()
    expectedController.panelAppIsRunning = { _ in true }
    expectedController.panelLaunch = { _, _ in expectedLaunches.count += 1 }
    test.check(expectedController.setPanel(.on), "fixture opens the dock for the expected losses")
    for loss in 1...3 {
        test.check(dockBudgetWindow(expectedFixture, expectedController, 500 + loss), "fixture docks the window for expected loss \(loss)")
        now += refill
        expectedController.panelLoss[WindowId(500 + loss)] = .expected
        expectedController.panelWindowDestroyed(WindowId(500 + loss))
        test.check(
            expectedController.panelLoss[WindowId(500 + loss)] == nil,
            "expected loss \(loss) consumes the mark"
        )
        test.check(
            expectedController.panel?.open == true && expectedController.panelContentSince != nil,
            "expected loss \(loss) keeps the dock open with recovery in flight"
        )
        expectedController.panelRefillDueNow()
        test.check(
            expectedLaunches.count == loss + 1,
            "expected loss \(loss) relaunches (\(expectedLaunches.count) launches)"
        )
    }
    test.check(
        expectedController.panel?.open == true && expectedLaunches.count == 4,
        "three expected losses never trip the close budget"
    )

    var quitNow: CFAbsoluteTime = 2000
    let quitFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { quitNow })
    let quitController = panel(quitFixture, settings: config.panel)
    let quitLaunches = PanelLaunchCounter()
    var appRunning = true
    quitController.panelAppIsRunning = { _ in appRunning }
    quitController.panelLaunch = { _, _ in quitLaunches.count += 1 }
    test.check(quitController.setPanel(.on), "fixture opens the dock for the quit cycles")
    for cycle in 1...3 {
        test.check(dockBudgetWindow(quitFixture, quitController, 600 + cycle), "fixture docks the window for quit cycle \(cycle)")
        quitNow += refill
        appRunning = true
        quitController.panelWindowDestroyed(WindowId(600 + cycle))
        appRunning = false
        test.check(quitController.panel?.open == true, "quit cycle \(cycle) keeps the dock open")
        quitController.panelRefillDueNow()
        test.check(
            quitLaunches.count == cycle + 1,
            "quit cycle \(cycle) relaunches (\(quitLaunches.count) launches)"
        )
        appRunning = true
    }
    test.check(
        quitController.panel?.open == true && quitLaunches.count == 4,
        "three quit cycles reopen the dock every time"
    )
}

func panelCloseBudgetResetsOnEveryOpen(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)

    var now: CFAbsoluteTime = 1000
    let reopenFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let reopenController = panel(reopenFixture, settings: config.panel)
    let reopenLaunches = PanelLaunchCounter()
    reopenController.panelAppIsRunning = { _ in true }
    reopenController.panelLaunch = { _, _ in reopenLaunches.count += 1 }
    test.check(reopenController.setPanel(.on), "fixture opens the dock for the panel on reset")
    for close in 1...2 {
        test.check(dockBudgetWindow(reopenFixture, reopenController, 700 + close), "fixture docks window \(close) for the panel on reset")
        now += refill
        reopenController.panelWindowDestroyed(WindowId(700 + close))
        test.check(reopenController.panel?.open == true, "close \(close) keeps the dock open")
        reopenController.panelRefillDueNow()
        test.check(reopenLaunches.count == close + 1, "close \(close) relaunches (\(reopenLaunches.count) launches)")
    }
    test.check(dockBudgetWindow(reopenFixture, reopenController, 703), "the third window docks before panel on")
    let beforeOn = reopenLaunches.count
    test.check(reopenController.setPanel(.on), "panel on while open is accepted")
    test.check(reopenController.panel?.open == true, "panel on while open keeps the dock open")
    now += refill
    reopenController.panelWindowDestroyed(WindowId(703))
    test.check(
        reopenController.panel?.open == true && reopenController.panelContentSince != nil,
        "one close after panel on while open keeps the dock"
    )
    reopenController.panelRefillDueNow()
    test.check(
        reopenLaunches.count == beforeOn + 1,
        "panel on while open reset the budget, so the close relaunches (\(reopenLaunches.count) launches)"
    )

    var tripNow: CFAbsoluteTime = 2000
    let adoptedFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { tripNow })
    let adoptedController = panel(adoptedFixture, settings: config.panel)
    let adoptedLaunches = PanelLaunchCounter()
    adoptedController.panelAppIsRunning = { _ in true }
    adoptedController.panelLaunch = { _, _ in adoptedLaunches.count += 1 }
    test.check(adoptedController.setPanel(.on), "fixture opens the dock for the adoption reopen")
    for close in 1...3 {
        test.check(dockBudgetWindow(adoptedFixture, adoptedController, 800 + close), "fixture docks window \(close) for the adoption trip")
        tripNow += refill
        adoptedController.panelWindowDestroyed(WindowId(800 + close))
        if close < 3 {
            adoptedController.panelRefillDueNow()
        }
    }
    test.check(adoptedController.panel?.open != true, "three closes trip the dock before the adoption")
    test.check(dockBudgetWindow(adoptedFixture, adoptedController, 803), "an at-dock window is adopted after the trip")
    test.check(adoptedController.panel?.open == true, "the adoption reopens the dock")
    let beforeClose = adoptedLaunches.count
    tripNow += refill
    adoptedController.panelWindowDestroyed(WindowId(803))
    test.check(
        adoptedController.panel?.open == true && adoptedController.panelContentSince != nil,
        "one close after the adoption reopen keeps the dock"
    )
    adoptedController.panelRefillDueNow()
    test.check(
        adoptedLaunches.count == beforeClose + 1,
        "the adoption reopen reset the budget, so one close relaunches (\(adoptedLaunches.count) launches)"
    )
}

func panelCloseBudgetIgnoresConfirmedEngineLosses(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)

    var rebuildNow: CFAbsoluteTime = 1000
    let rebuildFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { rebuildNow })
    let rebuildController = panel(rebuildFixture, settings: config.panel)
    let rebuildLaunches = PanelLaunchCounter()
    rebuildController.panelAppIsRunning = { _ in true }
    rebuildController.panelLaunch = { _, _ in rebuildLaunches.count += 1 }
    test.check(rebuildController.setPanel(.on), "fixture opens the dock for the engine losses")
    for loss in 1...3 {
        test.check(dockBudgetWindow(rebuildFixture, rebuildController, 500 + loss), "fixture docks window \(loss) for the engine loss")
        rebuildNow += refill
        _ = rebuildFixture.updateDisplayContexts(to: [monitor])
        rebuildController.sweepDeadPanelWindows(alive: [:])
        test.check(
            rebuildController.panel?.open == true && (rebuildController.panelCloseStreak[0]?.closes ?? 0) == 0,
            "engine loss \(loss) keeps the dock open with no close counted"
        )
        rebuildController.panelLastLaunchAt[0] = nil
        rebuildController.panelRefillDueNow()
        test.check(
            rebuildLaunches.count == loss + 1,
            "engine loss \(loss) relaunches (\(rebuildLaunches.count) launches)"
        )
        rebuildController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    }
    test.check(
        rebuildController.panel?.open == true && rebuildLaunches.count == 4,
        "three engine losses never trip the close budget"
    )

    var userNow: CFAbsoluteTime = 2000
    let userFixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { userNow })
    let userController = panel(userFixture, settings: config.panel)
    let userLaunches = PanelLaunchCounter()
    userController.panelAppIsRunning = { _ in true }
    userController.panelLaunch = { _, _ in userLaunches.count += 1 }
    test.check(userController.setPanel(.on), "fixture opens the dock for the user close after a loss")
    test.check(dockBudgetWindow(userFixture, userController, 600), "fixture docks the window for the user close")
    userNow += refill
    _ = userFixture.updateDisplayContexts(to: [monitor])
    userController.sweepDeadPanelWindows(alive: [:])
    test.check(
        userController.panel?.open == true && (userController.panelCloseStreak[0]?.closes ?? 0) == 0,
        "one engine loss counts no close before the user close"
    )
    userController.panelLastLaunchAt[0] = nil
    userController.panelRefillDueNow()
    test.check(dockBudgetWindow(userFixture, userController, 601), "the replacement window docks after the engine loss")
    userNow += refill
    userController.panelWindowDestroyed(WindowId(601))
    test.check(
        userController.panel?.open == true && (userController.panelCloseStreak[0]?.closes ?? 0) == 1,
        "a user destroy after an engine loss counts as the first close"
    )
    userController.panelRefillDueNow()
    test.check(userLaunches.count == 3, "the first user close relaunches (\(userLaunches.count) launches)")
}

func panelCloseBudgetResetsOnASpaceRestore(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the Space restore")
    for close in 1...3 {
        test.check(dockBudgetWindow(fixture, controller, 700 + close), "fixture docks window \(close) before the Space restore")
        now += refill
        controller.panelWindowDestroyed(WindowId(700 + close))
        if close < 3 {
            controller.panelRefillDueNow()
        }
    }
    test.check(controller.panel?.open != true, "three closes trip the dock before the Space restore")

    let restored = WindowId(704)
    fixture.register(budgetWindow(704))
    fixture.restoreContext(on: monitor, region: PanelController.contextState(
        panel: PanelState(windows: [0: restored], selected: 0, open: true), maximized: false), focusing: nil)
    test.check(
        controller.panel?.open == true && controller.panel?.windows[0] == restored,
        "the Space restore opens the dock with its window"
    )
    now += refill
    controller.panelWindowDestroyed(restored)
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "one close after the Space restore keeps the dock open at close 1"
    )
    controller.panelRefillDueNow()
    test.check(launches.count == 4, "the first close after the Space restore relaunches (\(launches.count) launches)")

    test.check(dockBudgetWindow(fixture, controller, 705), "the second window docks after the Space restore")
    now += refill
    controller.panelWindowDestroyed(WindowId(705))
    test.check(controller.panel?.open == true, "the second close after the Space restore keeps the dock open")
    controller.panelRefillDueNow()
    test.check(dockBudgetWindow(fixture, controller, 706), "the third window docks after the Space restore")
    now += refill
    controller.panelWindowDestroyed(WindowId(706))
    test.check(controller.panel?.open != true, "three closes after the Space restore trip the dock")
}

func panelCloseBudgetDropsAMarkWhenTheSlotTakesTheRecordAgain(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the surviving record")
    let id = WindowId(900)
    test.check(dockBudgetWindow(fixture, controller, 900), "the dock keeps the window the rebuild will mark")
    _ = fixture.updateDisplayContexts(to: [monitor])
    test.check(controller.panelLoss[id] != nil, "the rebuild marks the surviving window")
    controller.panel?.windows[0] = nil
    test.check(dockBudgetWindow(fixture, controller, 900), "the surviving window's slot takes its record again")
    now += refill
    controller.panelWindowDestroyed(id)
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "a user close after the record is taken again counts 1"
    )
}

func panelCloseBudgetDropsAMarkWhenTheSweepSeesTheWindowAlive(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the sweep liveness")
    let id = WindowId(910)
    test.check(dockBudgetWindow(fixture, controller, 910), "the dock keeps the window the sweep will find alive")
    _ = fixture.updateDisplayContexts(to: [monitor])
    test.check(controller.panelLoss[id] != nil, "the rebuild marks the window before the sweep")
    let living: [WindowId: Box] = [id: Box(x: 660, y: 8, width: 332, height: 784)]
    controller.sweepDeadPanelWindows(alive: living)
    test.check(controller.panelLoss[id] != nil, "the first living sighting keeps the mark")
    controller.sweepDeadPanelWindows(alive: living)
    test.check(controller.panelLoss[id] == nil, "the second living sighting drops the mark")
    now += refill
    controller.panelWindowDestroyed(id)
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "a user close after the sweep liveness counts 1"
    )
}

func panelCloseBudgetWaitsForASecondSweepSighting(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the animation race")
    let id = WindowId(930)
    test.check(dockBudgetWindow(fixture, controller, 930), "the dock keeps the window the sweep will list once")
    _ = fixture.updateDisplayContexts(to: [monitor])
    test.check(controller.panelLoss[id] != nil, "the rebuild marks the window before the race")
    controller.sweepDeadPanelWindows(alive: [id: Box(x: 660, y: 8, width: 332, height: 784)])
    test.check(controller.panelLoss[id] != nil, "one living sighting keeps the mark")
    controller.sweepDeadPanelWindows(alive: [:])
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
        "the confirmation after one living sighting is not a user close"
    )
}

func panelCloseBudgetSpaceRestoreDropsAMark(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the Space restore")
    let id = WindowId(940)
    test.check(dockBudgetWindow(fixture, controller, 940), "the dock keeps the window the rebuild will mark")
    _ = fixture.updateDisplayContexts(to: [monitor])
    test.check(controller.panelLoss[id] != nil, "the rebuild marks the window before the restore")
    controller.panel?.windows[0] = nil
    fixture.register(budgetWindow(940))
    fixture.restoreContext(on: monitor, region: PanelController.contextState(
        panel: PanelState(windows: [0: id], selected: 0, open: true), maximized: false), focusing: nil)
    test.check(
        controller.panel?.windows[0] == id,
        "the Space restore reinstates the recycled id"
    )
    now += refill
    controller.panelWindowDestroyed(id)
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "a close of the restored window counts 1"
    )
}

func panelCloseBudgetResetsWhenTheAppQuitsBeforeTheDestroy(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock before the quit")
    for close in 1...2 {
        test.check(dockBudgetWindow(fixture, controller, 500 + close), "the dock takes window \(close) before the quit")
        now += refill
        controller.panelWindowDestroyed(WindowId(500 + close))
        test.check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == close,
            "close \(close) before the quit counts"
        )
        controller.panelRefillDueNow()
    }
    test.check(dockBudgetWindow(fixture, controller, 503), "the dock takes the window the quit catches")
    controller.panelAppIsRunning = { _ in false }
    now += refill
    controller.panelWindowDestroyed(WindowId(503))
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
        "a quit before the destroy starts a fresh budget"
    )
    controller.panelAppIsRunning = { _ in true }
    controller.panelLastLaunchAt[0] = nil
    controller.panelRefillDueNow()
    test.check(dockBudgetWindow(fixture, controller, 504), "the replacement window docks after the quit")
    now += refill
    controller.panelWindowDestroyed(WindowId(504))
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "the next user close after the quit counts 1"
    )
}

func panelCloseBudgetClearsMarksWhenTheDockTrips(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    var config = budgetConfig()
    config.panel.apps.append(
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    )
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the two-slot dock for the trip")
    test.check(dockBudgetWindow(fixture, controller, 800), "the first slot takes a window before the trip")
    test.check(dockBudgetWindow(fixture, controller, 801), "the second slot keeps a survivor across the trip")
    _ = fixture.updateDisplayContexts(to: [monitor])
    test.check(
        controller.panelLoss[WindowId(800)] != nil
            && controller.panelLoss[WindowId(801)] != nil,
        "the rebuild marks both dock windows"
    )
    now += refill
    controller.panelWindowDestroyed(WindowId(800))
    controller.panelRefillDueNow()
    for close in 1...3 {
        test.check(dockBudgetWindow(fixture, controller, 801 + close), "the trip's close \(close) docks a window")
        now += refill
        controller.panelWindowDestroyed(WindowId(801 + close))
        if close < 3 { controller.panelRefillDueNow() }
    }
    test.check(controller.panel?.open != true, "three closes trip the dock")
    test.check(controller.panel?.windows[1] == WindowId(801), "the survivor stays in the second slot")
    controller.cyclePanel(1)
    test.check(controller.setPanel(.on), "the second slot reopens the dock")
    now += refill
    controller.panelWindowDestroyed(WindowId(801))
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[1]?.closes ?? 0) == 1,
        "the survivor's first close after the trip counts 1"
    )
}

func panelCloseBudgetSweepClearsWhenTheAppIsGone(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    let config = budgetConfig()
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the dock for the sweep-only reset")
    test.check(dockBudgetWindow(fixture, controller, 950), "the first window docks before the quit")
    now += refill
    controller.panelWindowDestroyed(WindowId(950))
    controller.panelRefillDueNow()
    test.check(dockBudgetWindow(fixture, controller, 951), "the second window docks before the monitor goes away")
    fixture.replaceMonitorsPreservingContexts([])
    now += refill
    controller.panelWindowDestroyed(WindowId(951))
    test.check(
        (controller.panelCloseStreak[0]?.closes ?? 0) == 2,
        "the destroy without a monitor counts the second close"
    )
    controller.panelAppIsRunning = { _ in false }
    now += PanelController.panelRecoveryTimeout
    controller.panelRecoverySweep(now: now)
    test.check(
        (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
        "the sweep clears the streak when the app is gone"
    )
}

func panelCloseBudgetResetsOnASlotSwitch(_ test: inout SelfTest) {
    let monitor = budgetMonitor()
    var config = budgetConfig()
    config.panel.apps.append(
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    )
    let refill = PanelController.panelRefillDelay(appRunning: true)
    var now: CFAbsoluteTime = 1000
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core, clock: { now })
    let controller = panel(fixture, settings: config.panel)
    let launches = PanelLaunchCounter()
    controller.panelAppIsRunning = { _ in true }
    controller.panelLaunch = { _, _ in launches.count += 1 }
    test.check(controller.setPanel(.on), "fixture opens the two-slot dock for the cycle")
    test.check(dockBudgetWindow(fixture, controller, 700), "the first slot takes a window before the cycle")
    test.check(dockBudgetWindow(fixture, controller, 701), "the second slot takes a window before the cycle")
    now += refill
    controller.panelWindowDestroyed(WindowId(700))
    controller.panelRefillDueNow()
    test.check(dockBudgetWindow(fixture, controller, 702), "the first close docks a replacement")
    now += refill
    controller.panelWindowDestroyed(WindowId(702))
    controller.panelRefillDueNow()
    test.check(dockBudgetWindow(fixture, controller, 703), "the second close docks a replacement")
    test.check(
        (controller.panelCloseStreak[0]?.closes ?? 0) == 2,
        "two closes accumulate before the cycle"
    )
    controller.cyclePanel(1)
    controller.cyclePanel(1)
    test.check(controller.panel?.selected == 0, "two cycle steps return to the first slot")
    now += refill
    controller.panelWindowDestroyed(WindowId(703))
    test.check(
        controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
        "the slot switch resets the budget"
    )
}

func panelAdoptionAndToggle(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let docked = SelfTest.record(
        windowID: WindowId(10),
        pid: 111,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 660, y: 8, width: 332, height: 784)
    )
    let parked = SelfTest.record(
        windowID: WindowId(11),
        pid: 111,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 999, y: 799, width: 300, height: 784)
    )
    fixture.register(docked)
    fixture.register(parked)

    test.check(controller.setPanel(.on), "setPanel(on) adopts and opens the dock")
    test.check(
        controller.panelSelectedWindow() == WindowId(11) && controller.panel?.open == true,
        "setPanel(on) docks the parked candidate OPEN"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "setPanel(on) reserves the dock strip"
    )
    let dockFrame = fixture.lastAppliedFrame(of: WindowId(11))
    let expected = controller.panelFrame(for: monitor)
    test.check(
        dockFrame != nil && test.near(dockFrame!.x, expected.x) && test.near(dockFrame!.width, expected.width),
        "setPanel(on) writes the dock frame"
    )

    test.check(controller.setPanel(.off), "setPanel(off) closes the dock")
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16),
        "setPanel(off) releases the reservation"
    )

    let disabled = Config()
    let disabledEngineFixture = RegionKernelFixture(monitors: [monitor], config: disabled)
    let disabledEngineController = panel(disabledEngineFixture)
    test.check(!disabledEngineController.panelEnabled, "empty panel config disables the dock")
    test.check(!disabledEngineController.setPanel(.toggle), "setPanel on a disabled dock fails")
    test.check(!disabledEngineController.adoptPanelWindowsIfVacant(), "disabled dock adopts nothing")
}

func panelBackgroundClaimRules(_ test: inout SelfTest) {
    let dock = Box(x: 700, y: 8, width: 292, height: 784)
    test.check(
        PanelController.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 784), dock: dock),
        "dock frame: an exact match sits at the dock"
    )
    test.check(
        PanelController.frameSitsAtDock(frame: Box(x: 600, y: 8, width: 392, height: 784), dock: dock),
        "dock frame: a different width still sits at the dock (right-anchored)"
    )
    test.check(
        !PanelController.frameSitsAtDock(frame: Box(x: 100, y: 8, width: 292, height: 784), dock: dock),
        "dock frame: a mid-screen window does not"
    )
    test.check(
        !PanelController.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 200), dock: dock),
        "dock frame: a short strip over the dock is not dock content"
    )

    test.check(
        PanelController.panelBackgroundClaim(parked: true, atDock: false, titleMarked: false, launchPending: false),
        "claim: parked windows (the hidden dock) are dock content"
    )
    test.check(
        PanelController.panelBackgroundClaim(parked: false, atDock: true, titleMarked: false, launchPending: false),
        "claim: a window at the dock frame re-opens the dock"
    )
    test.check(
        PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: true, launchPending: false),
        "claim: title-marked windows are dock content by definition"
    )
    test.check(
        PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: true),
        "claim: the panel's own pending launch may dock"
    )
    test.check(
        !PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: false),
        "claim: a fresh on-screen window of an unfiltered app is the user's"
    )

    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.register(
        SelfTest.record(
            windowID: WindowId(7),
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 100, y: 200, width: 332, height: 400)
        )
    )
    test.check(
        !controller.adoptPanelWindowsIfVacant(),
        "background sweep does not claim a mid-screen window of the app"
    )
    test.check(controller.panel == nil, "no dock was built from the user's window")
    test.check(
        controller.adoptPanelWindowsIfVacant(explicit: true),
        "the explicit panel-on flow may still adopt it"
    )
    test.check(controller.panelSelectedWindow() == WindowId(7), "explicit adoption docks the window")
}

func panelNeverStealsAssignedWindow(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    for (id, owner) in [(WindowId(1), "kitty"), (WindowId(2), "Vivaldi")] {
        fixture.register(
            SelfTest.record(
                windowID: id,
                pid: 111,
                ownerName: owner,
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        )
    }
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(1), WindowId(2)], in: workspace, policy: fixture.modelPolicy())
    test.check(workspace.state.columns.count == 2, "fixture starts with two tiled columns")

    test.check(!controller.adoptPanelWindowsIfVacant(), "an all-assigned matching app adopts nothing")
    test.check(controller.panel == nil, "no dock without an unassigned candidate")
    test.check(
        workspace.state.columns.flatMap { $0 }.contains(WindowId(2)),
        "the assigned Vivaldi window keeps its column"
    )
    test.check(controller.panelSelectedWindow() == nil, "no window is docked while only assigned candidates exist")

    fixture.register(
        SelfTest.record(
            windowID: WindowId(3),
            pid: 111,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    )
    test.check(controller.adoptPanelWindowsIfVacant(), "the dedicated unassigned window docks")
    test.check(controller.panelSelectedWindow() == WindowId(3), "the dedicated window is the dock")
    test.check(
        workspace.state.columns.flatMap { $0 } == [WindowId(1), WindowId(2)],
        "the tiling is untouched by the dedicated dock"
    )
}

func panelAdoptionDoorsLeaveForeignWindowsAlone(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        )
    ]
    func window(_ id: WindowId, owner: String, frame: Box) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: owner,
            title: "",
            classification: .tiled,
            frame: frame
        )
    }

    let recoveryFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let recoveryController = panel(recoveryFixture, settings: config.panel)
    let docked = window(WindowId(10), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
    recoveryFixture.register(docked)
    recoveryController.panel = PanelState(windows: [0: docked.windowID], selected: 0, open: true)
    recoveryController.panelWindowDestroyed(docked.windowID)
    test.check(
        recoveryController.panel?.open == true && recoveryController.panelContentSince != nil,
        "fixture: the shown dock window died into recovery"
    )
    let overlayOwned = window(WindowId(11), owner: "Vivaldi", frame: Box(x: 340, y: 300, width: 320, height: 200))
    recoveryFixture.register(overlayOwned)
    recoveryFixture.claimFloatingWindow(overlayOwned.windowID, owner: "overlay")
    test.check(
        overlayOwned.isTiled,
        "fixture: the pinned claim still reads tiling-tiled until the overlay floats it"
    )
    recoveryController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    recoveryController.panelRefillDueNow()
    test.check(recoveryController.panelLaunchPending, "fixture: the recovery refill is waiting on a launch")
    test.check(
        !recoveryController.adoptPanelWindowsIfVacant(),
        "panel recovery does not dock the window the caps overlay pinned"
    )
    test.check(
        recoveryController.panelSelectedWindow() == nil && recoveryController.panel?.windows[0] == nil,
        "the recovered slot stays vacant for its launch"
    )
    test.check(
        recoveryController.panelContentSince != nil,
        "the vacant shown slot keeps its recovery and the give-up deadline"
    )
    recoveryFixture.detachOwnedWindow(overlayOwned)
    test.check(
        overlayOwned.tilingMode == .userFloating && !recoveryController.isPanelWindow(overlayOwned.windowID),
        "the caps summon owns the window, the dock never does"
    )

    var twoSlots = config
    twoSlots.panel.apps.append(
        PanelApp(
            bundleIdentifier: "net.kovidgoyal.kitty", ownerName: "kitty", titleContains: "", launchArgument: ""
        )
    )
    let switcherFixture = RegionKernelFixture(monitors: [monitor], config: twoSlots.core)
    let switcherController = panel(switcherFixture, settings: twoSlots.panel)
    let shown = window(WindowId(20), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
    switcherFixture.register(shown)
    switcherController.panel = PanelState(windows: [0: shown.windowID], selected: 0, open: true)
    let fresh = window(WindowId(21), owner: "kitty", frame: Box(x: 120, y: 140, width: 320, height: 400))
    switcherFixture.register(fresh)
    test.check(
        switcherController.canAdoptPanel(fresh) && !switcherController.panelClaimEligible(fresh),
        "fixture: the fresh window passes explicit adoption and no background claim"
    )
    switcherController.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
    switcherController.cyclePanel(1)
    test.check(switcherController.panel?.selected == 1, "the switch still selects the requested slot")
    test.check(
        switcherController.panel?.windows[1] == nil && !switcherController.isPanelWindow(fresh.windowID),
        "a vacant-slot switch does not dock the user's fresh window"
    )
    test.check(
        fresh.isTiled && switcherFixture.tiledAssignment(of: fresh.windowID) == nil,
        "the fresh window keeps its tiling disposition and stays unassigned"
    )
    test.check(
        switcherController.panelContentSince != nil && switcherController.panelLaunchPending,
        "the vacant shown slot starts recovery and its own launch instead"
    )
}

func panelUserResizeIsRemembered(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0.25
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let record = SelfTest.record(
        windowID: WindowId(10),
        pid: 111,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 750, y: 8, width: 242, height: 784)
    )
    fixture.register(record)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
    test.check(
        test.near(controller.panelWidth(for: monitor), 250),
        "default width comes from the fraction before any resize"
    )

    SelfTest.update(record, frame: Box(x: 592, y: 8, width: 400, height: 784))
    controller.applyPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 400),
        "a user resize becomes the saved dock width"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 400 - 8),
        "the reservation follows the resized width"
    )
    let docked = fixture.lastAppliedFrame(of: WindowId(10))
    test.check(
        docked != nil && test.near(docked!.width, 400) && test.near(docked!.x, 1000 - 8 - 400),
        "the dock re-glues to the right edge at the resized width"
    )

    SelfTest.update(record, frame: Box(x: 900, y: 8, width: 50, height: 784))
    controller.applyPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 160),
        "a too-narrow resize clamps to the minimum"
    )

    let snapshot = fixture.snapshotForPersistence()
    test.check(
        test.near(fixture.persistedState().regionWidths[0] ?? 0, 160),
        "the resized width is carried in the snapshot"
    )
    test.check(fixture.persistedState().valid, "snapshot with a panel width stays valid")
    let successorFixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let successorController = panel(successorFixture, settings: config.panel)
    successorFixture.restore(from: snapshot)
    test.check(
        test.near(successorController.panelWidth(for: monitor), 160),
        "the resized width survives the restore"
    )

    let before = controller.panelWidth(for: monitor)
    SelfTest.update(record, frame: Box(x: 832, y: 30, width: 160, height: 700))
    controller.applyPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), before),
        "a width-unchanged gesture does not touch the saved width"
    )
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(10))?.height ?? 0, 784),
        "a height-only resize rubber-bands back to the dock height"
    )
}

func panelSavedWidthFitsTheCurrentWorkArea(_ test: inout SelfTest) {
    let wide = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 3440, height: 1440),
        frame: Box(x: 0, y: 0, width: 3440, height: 1440)
    )
    let scaled = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1920, height: 1080),
        frame: Box(x: 0, y: 0, width: 1920, height: 1080)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    func dockWindow(frame: Box) -> WindowRecord {
        SelfTest.record(
            windowID: WindowId(10), pid: 111,
            ownerName: "Vivaldi", title: "", classification: .tiled, frame: frame
        )
    }

    let fixture = RegionKernelFixture(monitors: [wide], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let record = dockWindow(frame: Box(x: 3440 - 8 - 300, y: 8, width: 300, height: 1424))
    fixture.register(record)
    test.check(controller.setPanel(.on), "fixture docks on the wide work area")
    SelfTest.update(record, frame: Box(x: 3440 - 8 - 2064, y: 8, width: 2064, height: 1424))
    controller.applyPanelUserResize(record.windowID)
    test.check(
        test.near(controller.panelWidth(for: wide), 2064),
        "the drag band allows a 2064pt dock on the wide work area"
    )
    let snapshot = fixture.snapshotForPersistence()
    test.check(
        test.near(fixture.persistedState().regionWidths[0] ?? 0, 2064) && fixture.persistedState().valid,
        "state.json carries the width the user dragged"
    )

    let scaledEngineFixture = RegionKernelFixture(monitors: [scaled], config: config.core)
    let scaledEngineController = panel(scaledEngineFixture, settings: config.panel)
    scaledEngineFixture.restore(from: snapshot)
    let restored = dockWindow(frame: Box(x: 0, y: 0, width: 300, height: 300))
    scaledEngineFixture.register(restored)
    test.check(scaledEngineController.setPanel(.on), "fixture re-opens the dock on the scaled work area")
    test.check(
        scaledEngineController.panelSelectedWindow() == restored.windowID,
        "fixture: the shown slot holds the restored dock window"
    )

    let workWidth = scaled.workArea.width
    let fitted = PanelController.clampedPanelWidth(2064, workAreaWidth: workWidth)
    let dock = scaledEngineFixture.lastAppliedFrame(of: restored.windowID)
    let area = scaledEngineFixture.tilingArea(for: scaled)
    test.check(dock != nil && test.near(dock!.width, fitted), "the saved width is clamped to the current work area")
    test.check(
        dock != nil && test.near(dock!.x + dock!.width, workWidth - 8),
        "the dock re-glues to the work area's inset right edge"
    )
    test.check(
        test.near(area.width, workWidth - 16 - fitted - 8),
        "the reservation fits the current work area"
    )
    test.check(
        dock != nil && dock!.x >= area.x + area.width - 0.5,
        "the tiling area ends at the dock's left border instead of running under it"
    )

    let wideAgainFixture = RegionKernelFixture(monitors: [wide], config: config.core)
    let wideAgainController = panel(wideAgainFixture, settings: config.panel)
    wideAgainFixture.restore(from: snapshot)
    test.check(
        test.near(wideAgainController.panelWidth(for: wide), 2064),
        "the dragged width returns on the wide work area"
    )
}

func panelConfiguredWidthFitsTheCurrentWorkArea(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1920, height: 1080),
        frame: Box(x: 0, y: 0, width: 1920, height: 1080)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 4096
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let record = SelfTest.record(
        windowID: WindowId(10), pid: 111,
        ownerName: "Vivaldi", title: "", classification: .tiled,
        frame: Box(x: 1400, y: 8, width: 500, height: 1064)
    )
    fixture.register(record)
    test.check(controller.setPanel(.on), "fixture docks the configured-width window")

    let workWidth = monitor.workArea.width
    let dock = fixture.lastAppliedFrame(of: record.windowID)
    let area = fixture.tilingArea(for: monitor)
    test.check(
        dock != nil && test.near(dock!.width, 1152),
        "a configured 4096pt width lands at 0.6 of a 1920pt work area"
    )
    test.check(
        dock != nil && test.near(dock!.x + dock!.width, workWidth - 8),
        "the dock re-glues to the work area's inset right edge"
    )
    test.check(
        test.near(area.width, workWidth - 16 - 1152 - 8),
        "the reservation fits inside the work area"
    )
    test.check(
        dock != nil && dock!.x >= area.x + area.width - 0.5,
        "the tiling area ends at the dock's left border instead of running under it"
    )
}

func panelOpenOnSuspendedDisplayDocksOnResume(_ test: inout SelfTest) {
    let monitor = SelfTest.isolatedDisplay(911, x: 200_000)
    var config = PanelTestConfig()
    config.panel.apps = [
        PanelApp(ownerName: "kitty", titleContains: "overflow-panel")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 5
    fixture.spaceOfDisplay = [monitor.id: 5]
    let record = SelfTest.isolatedRecord(52, on: monitor, space: 5)
    SelfTest.update(record, title: "overflow-panel")
    SelfTest.update(record, offScreen: false)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: 52], selected: 0, open: false)
    controller.snapPanelBackToDock()
    guard let parked = fixture.lastAppliedFrame(of: 52) else {
        test.check(false, "fixture parks the docked window")
        return
    }

    fixture.suspendedDisplays = [monitor.id]
    test.check(
        controller.setPanel(.on) && controller.panel?.open == true,
        "panel on during suspension still changes the dock model"
    )
    test.check(fixture.lastAppliedFrame(of: 52) == parked, "a suspended open publishes no dock frame")

    fixture.readSpaceSnapshot(showing: 5, on: [monitor.id])
    fixture.sessionSpaceDidChange()
    test.check(
        !fixture.suspendedDisplays.contains(monitor.id),
        "the confirmed topology lifts the suspension"
    )
    test.check(
        fixture.lastAppliedFrame(of: 52) == controller.panelShownFrame(for: monitor),
        "the resume path docks the window of a dock opened while suspended"
    )

    fixture.suspendedDisplays = [monitor.id]
    fixture.noteAppliedFrame(parked, of: 52)
    fixture.suspendedDisplays = []
    fixture.relayout(monitor, animated: false)
    test.check(
        fixture.lastAppliedFrame(of: 52) == controller.panelShownFrame(for: monitor),
        "a monitor publication docks the open panel"
    )
}

func panelUserResizePreviewsLive(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0.25
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let record = SelfTest.record(
        windowID: WindowId(10),
        pid: 111,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 750, y: 8, width: 242, height: 784)
    )
    fixture.register(record)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 250),
        "fixture baseline: the dock write landed at the fraction width"
    )

    fixture.beginResize(WindowId(10))
    SelfTest.update(record, frame: Box(x: 642, y: 8, width: 350, height: 784))
    controller.previewPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 350),
        "a live tick drives the reservation with the observed width"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 350 - 8),
        "the tiling reflows under the hand in real time"
    )
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 250),
        "the docked window itself is never written during the gesture"
    )

    SelfTest.update(record, frame: Box(x: 692, y: 8, width: 300, height: 784))
    controller.previewPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 300),
        "each live tick re-derives from the current observed width"
    )

    SelfTest.update(record, frame: Box(x: 692, y: 30, width: 300, height: 700))
    controller.previewPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 300),
        "a width-unchanged tick keeps the reservation"
    )

    fixture.cancelContext(on: monitor.id)
    SelfTest.update(record, frame: Box(x: 592, y: 8, width: 400, height: 784))
    controller.applyPanelUserResize(WindowId(10))
    test.check(
        test.near(controller.panelWidth(for: monitor), 400),
        "the release saves the final observed width"
    )
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 400)
            && test.near(fixture.lastAppliedFrame(of: WindowId(10))?.x ?? 0, 592),
        "the release re-glues the docked window at the final width"
    )
    test.check(
        test.near(fixture.persistedState().regionWidths[0] ?? 0, 400),
        "the final width persists (live ticks never wrote state)"
    )
}

func panelBoundarySplitterWorksFromTilingSide(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.visibleColumns = 2
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0.25
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let tiled = SelfTest.record(
        windowID: WindowId(1),
        pid: 111,
        ownerName: "kitty",
        title: "",
        classification: .tiled,
        frame: Box(x: 8, y: 8, width: 726, height: 784)
    )
    let docked = SelfTest.record(
        windowID: WindowId(10),
        pid: 222,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 742, y: 8, width: 250, height: 784)
    )
    fixture.register(tiled)
    fixture.register(docked)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(1)], in: workspace, policy: LayoutPolicy(visibleColumns: 2))
    fixture.relayout(monitor, animated: false)
    test.check(
        test.near(controller.panelWidth(for: monitor), 250)
            && test.near(fixture.tilingArea(for: monitor).width, 726),
        "fixture baseline: fraction dock reserves a quarter, one column fills the rest"
    )

    SelfTest.update(tiled, frame: Box(x: 8, y: 8, width: 776, height: 784))
    fixture.applyUserResize( WindowId(1), live: true)
    test.check(
        test.near(controller.panelWidth(for: monitor), 200),
        "live boundary tick: the reservation follows the dragged border (nothing did before)"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 776),
        "the tiling area grows under the hand in real time"
    )
    let dockFrame = fixture.lastAppliedFrame(of: WindowId(10))
    test.check(
        dockFrame != nil && test.near(dockFrame!.width, 200) && test.near(dockFrame!.x, 792),
        "the dock re-glues to the moving boundary live (one splitter from both sides)"
    )

    fixture.setRegionWidth(nil, for: monitor)
    fixture.applyUserResize( WindowId(1), live: false)
    test.check(
        test.near(controller.panelWidth(for: monitor), 200),
        "the release saves the interpreted boundary width"
    )
    test.check(
        test.near(fixture.persistedState().regionWidths[0] ?? 0, 200),
        "the boundary resize persists like a dock-side resize"
    )

    test.check(
        test.near(
            PanelController.panelWidthFromBoundaryDelta(-1000, currentWidth: 250, workAreaWidth: 1000),
            600
        ),
        "growing the dock past the 60% share clamps"
    )
    test.check(
        test.near(
            PanelController.panelWidthFromBoundaryDelta(1000, currentWidth: 250, workAreaWidth: 1000),
            160
        ),
        "shrinking the dock below the minimum clamps"
    )
}

func cornerResizeMovesBothAxes(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.visibleColumns = 2
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0.25
    config.panel.apps = [
        PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let top = SelfTest.record(
        windowID: WindowId(1),
        pid: 111,
        ownerName: "kitty",
        title: "",
        classification: .tiled,
        frame: Box(x: 8, y: 8, width: 726, height: 388)
    )
    let bottom = SelfTest.record(
        windowID: WindowId(2),
        pid: 111,
        ownerName: "kitty",
        title: "",
        classification: .tiled,
        frame: Box(x: 8, y: 404, width: 726, height: 388)
    )
    let docked = SelfTest.record(
        windowID: WindowId(10),
        pid: 222,
        ownerName: "Vivaldi",
        title: "",
        classification: .tiled,
        frame: Box(x: 742, y: 8, width: 250, height: 784)
    )
    fixture.register(top)
    fixture.register(bottom)
    fixture.register(docked)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(1)], in: workspace, policy: LayoutPolicy(visibleColumns: 2))
    SelfTest.stack(WindowId(2), inColumn: 0, of: workspace)
    fixture.relayout(monitor, animated: false)
    let origin = workspace.state
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(1))!.height, 388)
            && test.near(fixture.lastAppliedFrame(of: WindowId(2))!.y, 404),
        "fixture baseline: two equal rows in the boundary column"
    )

    SelfTest.update(top, frame: Box(x: 8, y: 8, width: 756, height: 448))
    fixture.applyUserResize( WindowId(1), live: true)
    test.check(
        test.near(controller.panelWidth(for: monitor), 220),
        "live corner tick: the right edge still drives the dock reservation"
    )
    let liveTop = fixture.lastAppliedFrame(of: WindowId(1))
    test.check(
        liveTop != nil && test.near(liveTop!.width, 756) && test.near(liveTop!.height, 448),
        "live corner tick: the row split follows the bottom edge in the same gesture"
    )
    test.check(
        test.near(fixture.lastAppliedFrame(of: WindowId(2))!.y, 464)
            && test.near(fixture.lastAppliedFrame(of: WindowId(2))!.height, 328),
        "live corner tick: the lower row gives the height back"
    )
    let liveDock = fixture.lastAppliedFrame(of: WindowId(10))
    test.check(
        liveDock != nil && test.near(liveDock!.x, 772) && test.near(liveDock!.width, 220),
        "live corner tick: the dock re-glues to the moving boundary"
    )

    SelfTest.restore(origin, to: workspace)
    fixture.setRegionWidth(nil, for: monitor)
    fixture.applyUserResize( WindowId(1), live: false)
    test.check(
        test.near(controller.panelWidth(for: monitor), 220)
            && test.near(fixture.lastAppliedFrame(of: WindowId(1))!.height, 448),
        "release: both the dock width and the row split land together"
    )
    test.check(
        test.near(fixture.persistedState().regionWidths[0] ?? 0, 220),
        "release: the corner-driven boundary width persists"
    )
}

func panelMultiSlotCycle(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(
            bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
        ),
        PanelApp(
            bundleIdentifier: "",
            ownerName: "kitty",
            titleContains: "overflow-panel",
            launchArgument: "--title overflow-panel second"
        ),
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    func record(_ id: WindowId, _ owner: String, _ title: String, parked: Bool) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: owner,
            title: title,
            classification: .tiled,
            frame: parked
                ? Box(x: 999, y: 799, width: 300, height: 784)
                : Box(x: 660, y: 8, width: 332, height: 784)
        )
    }
    fixture.register(record(WindowId(20), "kitty", "zsh — dotfiles", parked: false))
    test.check(!controller.adoptPanelWindowsIfVacant(), "an unfiltered-title kitty window docks nothing")

    fixture.register(record(WindowId(10), "Vivaldi", "Tabs", parked: true))
    fixture.register(record(WindowId(21), "kitty", "overflow-panel second", parked: true))
    test.check(controller.setPanel(.on), "setPanel(on) opens the multi-slot dock")
    test.check(
        controller.panelSelectedWindow() == WindowId(10) && controller.panel?.open == true,
        "slot 0 (Vivaldi) shows first"
    )
    test.check(controller.isPanelWindow(WindowId(21)), "the second kitty docks into slot 1")
    test.check(
        fixture.lastAppliedFrame(of: WindowId(21)) != nil
            && test.near(fixture.lastAppliedFrame(of: WindowId(21))!.x, 999),
        "the hidden slot's window parks bottom-right"
    )
    let reserved = fixture.tilingArea(for: monitor).width
    test.check(test.near(reserved, 1000 - 16 - 300 - 8), "the open dock reserves its strip")

    controller.cyclePanel(1)
    test.check(controller.panelSelectedWindow() == WindowId(21), "cycling selects the next slot")
    let dockFrame = controller.panelFrame(for: monitor)
    let shown = fixture.lastAppliedFrame(of: WindowId(21))
    test.check(
        shown != nil && test.near(shown!.x, dockFrame.x) && test.near(shown!.width, dockFrame.width),
        "the newly selected window takes the dock frame"
    )
    test.check(
        fixture.lastAppliedFrame(of: WindowId(10)) != nil
            && test.near(fixture.lastAppliedFrame(of: WindowId(10))!.x, 999),
        "the previous window parks"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, reserved),
        "cycling never changes the reservation"
    )

    controller.cyclePanel(1)
    test.check(controller.panelSelectedWindow() == WindowId(10), "cycling wraps forward to slot 0")
    controller.cyclePanel(-1)
    test.check(controller.panelSelectedWindow() == WindowId(21), "cycling wraps backward to the last slot")

    controller.cyclePanel(-1)
    controller.panelWindowDestroyed(WindowId(10))
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, reserved),
        "freeing the shown slot while open keeps the reservation (recovery in flight)"
    )
    test.check(controller.isPanelWindow(WindowId(21)), "the other slot keeps its window")
}

func panelReloadReconcilesSlots(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    let vivaldi = PanelApp(
        bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
    let kitty = PanelApp(
        bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    func fixture(_ apps: [PanelApp]) -> PanelTestConfig {
        var config = PanelTestConfig()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = apps
        return config
    }
    func record(_ id: WindowId, _ owner: String, _ title: String) -> WindowRecord {
        SelfTest.record(
            windowID: id,
            pid: 111,
            ownerName: owner,
            title: title,
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
    }
    let tilingWidth = 1000.0 - 16 - 300 - 8

    let shorterFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]).core)
    let shorterController = panel(shorterFixture, settings: fixture([vivaldi, kitty]).panel)
    let dock = shorterController.panelFrame(for: monitor)
    shorterFixture.register(record(WindowId(10), "Vivaldi", ""))
    shorterFixture.register(record(WindowId(11), "kitty", "overflow-panel"))
    test.check(shorterController.setPanel(.on), "fixture A: the two-slot dock opens")
    shorterController.cyclePanel(1)
    test.check(shorterController.panelSelectedWindow() == WindowId(11), "fixture A: the removed slot is the shown one")
    shorterController.togglePanelMaximize()
    test.check(shorterController.panelMaximized, "fixture A: the shown slot maximizes")

    let one = fixture([vivaldi])
    reload(shorterFixture, shorterController, one)

    test.check(
        one.panel.apps.indices.contains(shorterController.panel?.selected ?? -1),
        "a reload that removes slots clamps the selection into the new list"
    )
    test.check(
        !shorterController.panelMaximized,
        "a reload that clamps the shown slot clears the maximize"
    )
    test.check(
        shorterController.panelShownFrame(for: monitor) == dock,
        "the clamped slot's frame is the dock box, not the maximize box"
    )
    test.check(
        (shorterController.panel?.windows ?? [:]).keys.allSatisfy { one.panel.apps.indices.contains($0) },
        "no dock slot survives that the new config does not define"
    )
    test.check(
        !shorterController.isPanelWindow(WindowId(11)),
        "the removed slot's window leaves the dock"
    )
    test.check(
        shorterFixture.lastAppliedFrame(of: WindowId(10)) == dock,
        "the clamped slot's window is written at the dock strip"
    )
    test.check(
        test.near(shorterFixture.tilingArea(for: monitor).width, tilingWidth),
        "a reload off a maximized dock reserves the strip again"
    )
    test.check(
        shorterFixture.lastAppliedFrame(of: WindowId(11)) == nil,
        "the removed window keeps no frame the dock wrote"
    )

    let staleFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]).core)
    let staleController = panel(staleFixture, settings: fixture([vivaldi, kitty]).panel)
    staleFixture.register(record(WindowId(20), "Vivaldi", ""))
    test.check(staleController.setPanel(.on), "fixture B: the dock opens")
    staleController.panel?.selected = 1
    test.check(staleController.panelSelectedWindow() == nil, "fixture B: the selection points past the end")

    reload(staleFixture, staleController, fixture([vivaldi]))

    test.check(
        staleController.panel?.selected == 0 && staleController.panelSelectedWindow() == WindowId(20),
        "a stale past-the-end selection clamps onto the configured slot's window"
    )
    test.check(
        staleFixture.lastAppliedFrame(of: WindowId(20)) == dock,
        "the clamped window keeps the dock frame instead of being parked"
    )
    test.check(
        test.near(staleFixture.tilingArea(for: monitor).width, tilingWidth),
        "the shown dock reserves its strip again after the clamp"
    )

    let vacantFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]).core)
    let vacantController = panel(vacantFixture, settings: fixture([vivaldi, kitty]).panel)
    vacantFixture.register(record(WindowId(21), "kitty", "overflow-panel"))
    let fresh = record(WindowId(22), "Vivaldi", "")
    SelfTest.update(fresh, frame: Box(x: 40, y: 100, width: 300, height: 200))
    vacantFixture.register(fresh)
    vacantController.panel = PanelState(windows: [1: WindowId(21)], selected: 1, open: true)
    vacantController.togglePanelMaximize()
    test.check(vacantController.panelMaximized, "fixture C: the shown slot maximizes")
    vacantController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    reload(vacantFixture, vacantController, fixture([vivaldi]))

    test.check(
        vacantController.panel?.selected == 0 && vacantController.panel?.open == true,
        "a vacant clamp keeps the open dock on the remaining slot"
    )
    test.check(
        !vacantController.panelMaximized,
        "a vacant clamp clears the maximize with the slot it replaced"
    )
    test.check(
        vacantController.panelContentSince != nil && vacantController.panelLaunchPending,
        "a vacant clamp arms the content recovery and its launch wait"
    )
    test.check(
        !vacantController.isPanelWindow(WindowId(22)) && vacantController.panel?.windows[0] == nil,
        "a reload clamp refills under the background rule and leaves a fresh window out of the dock"
    )
    test.check(
        test.near(vacantFixture.tilingArea(for: monitor).width, tilingWidth),
        "the strip stays reserved while the vacated slot refills"
    )
    vacantController.panelRecoverySweep(now: (vacantController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
    test.check(
        vacantController.panel?.open != true && test.near(vacantFixture.tilingArea(for: monitor).width, 1000.0 - 16),
        "the give-up sweep still closes the dock and releases the strip"
    )
}

func panelTitleDecisionHoldsTiling(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(ownerName: "kitty", titleContains: "overflow-panel")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let record = SelfTest.record(
        windowID: WindowId(10),
        pid: 111,
        ownerName: "kitty",
        title: "",
        classification: .tiled,
        frame: Box(x: 660, y: 8, width: 332, height: 784)
    )
    fixture.register(record)

    test.check(
        controller.panelWantsTitleDecision(record, titleKnown: false),
        "unknown-title window of a filtered slot is held"
    )
    fixture.heldRegionWindows.insert(WindowId(10))
    test.check(
        controller.adoptPanelWindowsIfVacant() == false,
        "the sweep leaves held windows alone"
    )

    SelfTest.update(record, title: "overflow-panel second")
    fixture.titleKnown(WindowId(10))
    test.check(
        controller.panelSelectedWindow() == WindowId(10) || controller.panel?.windows[0] == WindowId(10),
        "a matching title docks the held window into its slot"
    )
    test.check(
        fixture.heldRegionWindows.isEmpty,
        "the hold clears after the decision"
    )

    let ordinary = SelfTest.record(
        windowID: WindowId(11),
        pid: 111,
        ownerName: "kitty",
        title: "",
        classification: .tiled,
        frame: Box(x: 40, y: 8, width: 332, height: 784)
    )
    fixture.register(ordinary)
    fixture.heldRegionWindows.insert(WindowId(11))
    SelfTest.update(ordinary, title: "~/github/dotfiles")
    fixture.titleKnown(WindowId(11))
    let workspace = fixture.workspaces(for: monitor.id)[0]
    test.check(
        workspace.state.columns.flatMap { $0 }.contains(WindowId(11)),
        "a non-matching title tiles the held window normally"
    )
}

func panelKnownTitleDecidesAtIntake(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(
            bundleIdentifier: "net.kovidgoyal.kitty",
            ownerName: "kitty",
            titleContains: "overflow-panel",
            launchArgument: "--single-instance --title overflow-panel"
        )
    ]
    func kernel() -> (fixture: RegionKernelFixture, controller: PanelController) {
        let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
        fixture.readPointerLocation = { Point(x: 200, y: 200) }
        return (fixture, panel(fixture, settings: config.panel))
    }
    func draft(_ id: WindowId, title: String?) -> NewWindowDraft {
        SelfTest.draft(
            windowID: id,
            pid: 993_002,
            ownerName: "kitty",
            title: title,
            classification: .tiled,
            frame: Box(x: 100, y: 100, width: 400, height: 400)
        )
    }
    defer {
        SelfTest.retireFocusLane(for: 993_002)
    }

    let (createdFixture, createdController) = kernel()
    let ordinary: WindowId = 950_201
    createdFixture.windowCreated(ordinary, draft: draft(ordinary, title: "~/github/dotfiles"))
    createdFixture.flushWrites()
    let workspace = createdFixture.workspaces(for: monitor.id)[0]
    test.check(
        workspace.state.columns.flatMap { $0 }.contains(ordinary) && !createdController.isPanelWindow(ordinary),
        "a known-title window of the panel app that does not carry the marker is tiled, not held"
    )
    test.check(
        createdFixture.lastAppliedFrame(of: ordinary) == createdFixture.tilingArea(for: monitor),
        "the known-title window is written at its tiling slot"
    )

    let (scannedFixture, scannedController) = kernel()
    let found: WindowId = 950_202
    let record = SelfTest.record(
        windowID: found,
        pid: 993_002,
        ownerName: "kitty",
        title: "~/github/dotfiles",
        classification: .tiled,
        frame: Box(x: 100, y: 100, width: 400, height: 400)
    )
    scannedFixture.newcomer(record)
    scannedFixture.flushWrites()
    test.check(
        scannedFixture.assignment(of: found) != nil && !scannedController.isPanelWindow(found),
        "a scanned known-title window of the panel app is tiled, not held"
    )
    test.check(
        scannedFixture.lastAppliedFrame(of: found) == scannedFixture.tilingArea(for: monitor),
        "the scanned known-title window is written at its tiling slot"
    )

    let (spaces, panels) = kernel()
    spaces.activeSpaceID = 7
    spaces.spaceOfDisplay = [monitor.id: 7]
    let first: WindowId = 950_210, second: WindowId = 950_211
    panels.panel = PanelState(windows: [:], selected: 0, open: true)
    spaces.windowCreated(first, draft: draft(first, title: "overflow-panel"))
    spaces.commitSpaceChange(to: 8, on: monitor.id)
    spaces.windowCreated(second, draft: draft(second, title: "overflow-panel"))
    spaces.settle()
    test.check(spaces.tiledAssignment(of: second) != nil && !panels.isPanelWindow(second),
               "a new terminal inheriting the panel title on Desktop 2 stays tiled")
    spaces.commitSpaceChange(to: 7, on: monitor.id)
    test.check(panels.isPanelWindow(first) && spaces.assignment(of: second) == nil,
               "Desktop 1 retains its own panel without Desktop 2's terminal")
    spaces.commitSpaceChange(to: 8, on: monitor.id)
    test.check(spaces.tiledAssignment(of: second) != nil && !panels.isPanelWindow(second),
               "returning to Desktop 2 restores the terminal as a tile")

    let (dockedFixture, dockedController) = kernel()
    dockedController.panel = PanelState(windows: [:], selected: 0, open: true)
    let dedicated: WindowId = 950_203
    dockedFixture.windowCreated(dedicated, draft: draft(dedicated, title: "overflow-panel — second"))
    dockedFixture.flushWrites()
    test.check(dockedController.isPanelWindow(dedicated), "a known marker title docks into its vacant slot")
    test.check(
        dockedFixture.lastAppliedFrame(of: dedicated) == dockedController.panelFrame(for: monitor),
        "the docked window is written at the dock strip"
    )
}

/// The panel's dock is the build's reserved region; a plugin reaching it
/// through the host fills it or returns it to the dock, set rather than toggled.
func panelReservedRegionFillIsIdempotent(_ test: inout SelfTest) {
    let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "self-test")]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.replaceMonitorsPreservingContexts([monitor])
    fixture.register(SelfTest.isolatedRecord(WindowId(10), on: monitor, space: 7))
    controller.panel = PanelState(windows: [0: WindowId(10)], selected: 0, open: true)
    fixture.focusedWindowID = WindowId(10)
    let host = fixture.host
    test.check(host.reservedRegionMonitor(window: WindowId(10), at: nil) == monitor.id,
          "a focused panel window reports its monitor as the reserved region")
    fixture.focusedWindowID = nil
    test.check(host.reservedRegionMonitor(window: nil, at: nil) == nil, "no panel focus and no pointer report no region")
    let dock = controller.panelFrame(for: monitor)
    test.check(host.reservedRegionMonitor(window: nil, at: Point(x: dock.x + dock.width / 2, y: dock.y + dock.height / 2)) == monitor.id,
          "the pointer over the dock reports its monitor as the reserved region")
    test.check(host.reservedRegionMonitor(window: nil, at: Point(x: 300, y: 700)) == nil,
          "the pointer over the columns reports no region")
    for (action, expected) in [(FillAction.off, false), (.on, true), (.on, true), (.off, false), (.off, false)] {
        host.setReservedRegionFill(action, on: monitor.id)
        test.check(controller.panelMaximized == expected, "reserved region fill \(action) sets, rather than toggles, its state")
    }
    let before = controller.panelMaximized
    host.setReservedRegionFill(.toggle, on: monitor.id + 1)
    test.check(controller.panelMaximized == before, "a fill on a monitor without the dock changes nothing")
}

func panelMaximizeCoversTiling(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(ownerName: "Vivaldi"),
        PanelApp(ownerName: "kitty", titleContains: "overflow-panel"),
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    for (id, owner, title) in [
        (WindowId(10), "Vivaldi", ""),
        (WindowId(21), "kitty", "overflow-panel second"),
    ] {
        fixture.register(
            SelfTest.record(
                windowID: id,
                pid: 111,
                ownerName: owner,
                title: title,
                classification: .tiled,
                frame: Box(x: 999, y: 799, width: 300, height: 784)
            )
        )
    }
    _ = controller.setPanel(.on)
    test.check(controller.panelSelectedWindow() == WindowId(10), "slot 0 shows")
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "open dock reserves its strip"
    )

    controller.togglePanelMaximize()
    test.check(controller.panelMaximized, "toggle maximizes the shown panel window")
    let full = fixture.tilingArea(for: monitor)
    test.check(
        test.near(full.width, 1000 - 16) && test.near(full.x, 8),
        "maximized panel reserves nothing (tiling area expands underneath)"
    )
    let frame = fixture.lastAppliedFrame(of: WindowId(10))
    test.check(
        frame != nil && test.near(frame!.x, 8) && test.near(frame!.width, 1000 - 16),
        "the maximized panel covers the whole outer-gap-inset work area"
    )

    controller.togglePanelMaximize()
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "unmaximize restores the reservation"
    )
    let docked = fixture.lastAppliedFrame(of: WindowId(10))
    test.check(
        docked != nil && test.near(docked!.x, 1000 - 8 - 300),
        "unmaximize re-glues the window to the dock box"
    )

    controller.togglePanelMaximize()
    let witness = SelfTest.record(
        windowID: WindowId(31),
        pid: 333,
        ownerName: "kitty",
        title: "witness",
        classification: .tiled,
        frame: Box(x: 8, y: 8, width: 700, height: 784)
    )
    fixture.register(witness)
    let witnessWorkspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(31)], in: witnessWorkspace, policy: LayoutPolicy(visibleColumns: 2))
    fixture.relayout(monitor, animated: false)
    let maximizedWitness = fixture.lastAppliedFrame(of: WindowId(31))
    test.check(
        maximizedWitness != nil && test.near(maximizedWitness!.width, 1000 - 16),
        "the tiled witness spans the maximize-expanded tiling area"
    )
    controller.cyclePanel(1)
    test.check(
        !controller.panelMaximized,
        "switching slots clears the panel maximize"
    )
    test.check(
        test.near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
        "after the slot switch the new window docks at the reserved strip"
    )
    let cycledWitness = fixture.lastAppliedFrame(of: WindowId(31))
    test.check(
        cycledWitness != nil && test.near(cycledWitness!.width, 1000 - 16 - 300 - 8),
        "cycling off a maximized panel republishes the tiled frames at the reserved width immediately"
    )
}

func panelTogglePresizesOffscreenHorizontalScrollColumns(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    var config = PanelTestConfig()
    config.visibleColumns = 2
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0
    config.panel.width = 300
    config.panel.apps = [
        PanelApp(ownerName: "Vivaldi")
    ]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let docked = SelfTest.record(
        windowID: WindowId(90), pid: 222, ownerName: "Vivaldi", title: "",
        classification: .tiled, frame: Box(x: 999, y: 799, width: 300, height: 784)
    )
    fixture.register(docked)
    let tiledIDs = [WindowId(91), WindowId(92), WindowId(93)]
    for id in tiledIDs {
        fixture.register(SelfTest.record(
            windowID: id, pid: 111, ownerName: "kitty", title: "",
            classification: .tiled, frame: Box(x: 8, y: 8, width: 488, height: 784)
        ))
    }
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile(tiledIDs, in: workspace, policy: LayoutPolicy(visibleColumns: 2))
    fixture.relayout(monitor, animated: false)

    let fullWidth = (1000.0 - 16 - 8) / 2
    let reservedWidth = (1000.0 - 16 - 300 - 8 - 8) / 2
    test.check(
        fixture.isParked(tiledIDs[2]) && test.near(fixture.lastAppliedFrame(of: tiledIDs[2])?.width ?? 0, fullWidth),
        "baseline: the third column is parked off-screen at the full-area column width"
    )

    test.check(controller.setPanel(.on), "panel opens")
    for id in tiledIDs {
        let frame = fixture.lastAppliedFrame(of: id) ?? Box()
        test.check(
            test.near(frame.width, reservedWidth),
            "opening the panel pre-sizes column \(id) (including off-screen horizontal scroll) to \(reservedWidth) (got \(frame.width))"
        )
    }
    test.check(fixture.isParked(tiledIDs[2]), "off-screen column stays parked after panel open")

    controller.togglePanelMaximize()
    for id in tiledIDs {
        let frame = fixture.lastAppliedFrame(of: id) ?? Box()
        test.check(
            test.near(frame.width, fullWidth),
            "maximizing the panel pre-sizes column \(id) back to \(fullWidth) (got \(frame.width))"
        )
    }

    controller.togglePanelMaximize()
    test.check(
        test.near(fixture.lastAppliedFrame(of: tiledIDs[2])?.width ?? 0, reservedWidth),
        "unmaximizing the panel pre-sizes the off-screen column back to \(reservedWidth)"
    )

    test.check(controller.setPanel(.off), "panel closes")
    for id in tiledIDs {
        let frame = fixture.lastAppliedFrame(of: id) ?? Box()
        test.check(
            test.near(frame.width, fullWidth),
            "closing the panel restores column \(id) (including off-screen horizontal scroll) to \(fullWidth) (got \(frame.width))"
        )
    }
    test.check(fixture.isParked(tiledIDs[2]), "off-screen column stays parked after panel close")
}

func panelSnapshotSurvivesPanelFocus(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
    let controller = panel(fixture)
    let workspace = fixture.workspaces(for: monitor.id)[0]
    SelfTest.tile([WindowId(1)], in: workspace, policy: fixture.modelPolicy())
    fixture.focusedWindowID = WindowId(1)
    controller.panel = PanelState(windows: [0: WindowId(99)], selected: 0, open: true)
    fixture.focusedWindowID = WindowId(99)

    let snapshot = fixture.persistedState()
    test.check(
        snapshot.focusedWindowID == nil,
        "the docked window is dropped from snapshot focus (outside the membership graph)"
    )
    test.check(snapshot.valid, "snapshot with panel focus stays valid")
}

/// A window another plugin holds is no candidate for the dock, though its slot is free.
func panelDoesNotAdoptAClaimedWindow(_ test: inout SelfTest) {
    let monitor = panelSuiteDisplay(927, x: 927_000)
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    let dock = panelSuiteRecord(WindowId(927_001), on: monitor, space: 7, owner: "Vivaldi")
    fixture.register(dock)
    test.check(controller.canAdoptPanel(dock), "fixture: an unclaimed window is a candidate")
    fixture.claimFloatingWindow(dock.windowID, owner: "caps-overlay")
    test.check(!controller.canAdoptPanel(dock), "the panel does not adopt a claimed window")
    fixture.releaseFloatingWindow(dock.windowID, owner: "caps-overlay")
    test.check(controller.canAdoptPanel(dock), "released, the window is a candidate again")
}

/// The follow-mouse memo is keyed by what the owner answers: a recovery or a pending
/// launch in flight changes the key, so the mouse is asked again.
func panelRecoveryAgesTheFollowMouseKey(_ test: inout SelfTest) {
    let fixture = RegionKernelFixture(config: Config())
    let controller = panel(fixture)
    let base = fixture.region.regionFocusKey
    controller.panelContentSince = 1
    let recovering = fixture.region.regionFocusKey
    test.check(
        recovering != base,
        "follow-mouse memo: panel recovery in flight invalidates the key"
    )
    controller.panelContentSince = nil
    controller.panelLaunchPending = true
    test.check(
        fixture.region.regionFocusKey != base && fixture.region.regionFocusKey != recovering,
        "follow-mouse memo: panel launch pending invalidates the key on its own"
    )
}

/// The daemon's exit gives a closed panel's window its place instead of its parked frame.
func panelShutdownUnparksItsWindows(_ test: inout SelfTest) {
    let monitor = panelSuiteDisplay(1, x: 0)
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    let dock = panelSuiteRecord(
        WindowId(996_001), on: monitor, owner: "Vivaldi",
        frame: Box(x: monitor.frame.x + 742, y: 8, width: 250, height: 784), pid: 111)
    fixture.register(dock)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture: the dock adopts its window")
    _ = controller.setPanel(.off)
    test.check(fixture.isParked(dock.windowID), "fixture: the closed panel's window is parked")
    fixture.shutdownRestore()
    let restored = fixture.lastAppliedFrame(of: dock.windowID) ?? Box()
    test.check(
        !fixture.isParked(dock.windowID)
            && restored == restored.clamped(into: monitor.frame) && restored.width > 1,
        "shutdown gives a closed panel's window its place on the display (got \(restored))"
    )
}

/// A Space the owner never archived a width for hands the display back to the configured
/// width.
func panelWidthReturnsToTheConfiguredOne(_ test: inout SelfTest) {
    let monitor = panelSuiteDisplay(901, x: 100_000)
    var config = PanelTestConfig()
    config.panel.widthFraction = 0.25
    config.panel.apps = []
    let fixture = RegionKernelFixture(monitors: [monitor], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]

    fixture.commitSpaceChange(to: 8, on: monitor.id)
    fixture.setRegionWidth(600, for: monitor)
    test.check(test.near(controller.panelWidth(for: monitor), 600), "fixture: the new Space carries a saved dock width")

    fixture.commitSpaceChange(to: 7, on: monitor.id)
    test.check(
        test.near(controller.panelWidth(for: monitor), 250),
        "returning to a Space with no saved width clears the display's saved width"
    )
}

/// Docking stamps the window with the Space of the dock's display, not the focused one.
func panelUsesDockDisplaySpace(_ test: inout SelfTest) {
    let primary = panelSuiteDisplay(901, x: 0)
    let secondary = panelSuiteDisplay(902, x: 1000)
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let fixture = RegionKernelFixture(monitors: [primary, secondary], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 8
    fixture.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
    let dock = panelSuiteRecord(
        WindowId(991_041), on: primary, owner: "Vivaldi", frame: controller.panelFrame(for: primary), pid: 991_001)
    fixture.register(dock)
    _ = controller.adoptPanel(dock)
    test.check(dock.spaceID == 7, "panel ownership is stamped with the dock display's Space even when another display holds focus")
    test.check(fixture.belongsToActiveSpace(dock), "dock on the non-focused visible display remains writable")
}

/// A dock on the display its window occupies reserves nothing elsewhere, and never forges
/// a Space tag to dock.
func panelAdmissionFollowsTheDockedWindowDisplay(_ test: inout SelfTest) {
    let primary = panelSuiteDisplay(901, x: 0)
    let secondary = panelSuiteDisplay(902, x: 1000)
    var config = PanelTestConfig()
    config.panel.apps = [PanelApp(ownerName: "Routing fixture", titleContains: "dedicated")]
    let fixture = RegionKernelFixture(monitors: [primary, secondary], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 8
    fixture.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
    fixture.readPointerLocation = { Point(x: 1200, y: 200) }
    let record = panelSuiteRecord(
        WindowId(992_141), on: secondary, space: 8, owner: "Routing fixture", title: "dedicated", pid: 992_001)
    fixture.register(record)
    test.check(fixture.belongsToActiveSpace(record), "secondary-display candidate is visible")
    fixture.adopt(record)
    test.check(controller.isPanelWindow(record.windowID), "the panel docks a window on the display that window occupies")
    test.check(controller.panelMonitor()?.id == secondary.id, "the dock moves the panel to that display")
    test.check(fixture.belongsToActiveSpace(record), "docked panel keeps candidate membership")
    test.check(fixture.regionReservation?.monitor != primary.id, "docking on the secondary display reserves nothing on the primary")
    test.check(record.spaceID == 8, "panel adoption never retags the window to pretend AX moved it between Spaces")
    SelfTest.update(record, space: nil)
    SelfTest.update(record, offScreen: false)
    fixture.spaceOfDisplay = [primary.id: 7]
    test.check(!controller.adoptPanel(record) && record.spaceID == nil, "unlearned secondary Space cannot authorize a primary dock or forge the primary tag")
    let target = fixture.admissionTarget(for: record)
    test.check(target?.monitor.id == secondary.id && target?.space == nil, "own-display admission keeps unlearned membership unknown until observed")
}

/// A resize of the dock's window that the display's loss cancels writes the pre-gesture
/// width back, and the width follows its display to a new runtime id.
func panelWidthSurvivesDisplayLoss(_ test: inout SelfTest) {
    let a = MonitorInfo(
        id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
        frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
        uuid: "00000000-0000-4000-8000-0000000A0A0A"
    )
    let b = MonitorInfo(
        id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
        frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
        uuid: "00000000-0000-4000-8000-0000000B0B0B"
    )
    var config = PanelTestConfig()
    config.innerGap = 8
    config.outerGap = 8
    config.panel.widthFraction = 0.25
    config.panel.apps = [PanelApp(ownerName: "Vivaldi")]
    let fixture = RegionKernelFixture(monitors: [a, b], config: config.core)
    let controller = panel(fixture, settings: config.panel)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [a.id: 7, b.id: 8]
    let dock = panelSuiteRecord(
        WindowId(992_201), on: a, owner: "Vivaldi",
        frame: Box(x: a.frame.x + 742, y: 8, width: 250, height: 784), pid: 992_001)
    fixture.register(dock)
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture: the dock adopts its window")
    SelfTest.update(dock, frame: Box(x: a.frame.x + 392, y: 8, width: 600, height: 784))
    controller.applyPanelUserResize(dock.windowID)
    test.check(test.near(controller.panelWidth(for: a), 600), "fixture: the dock carries a saved width")

    fixture.beginResize(dock.windowID)
    SelfTest.update(dock, frame: Box(x: a.frame.x + 832, y: 8, width: 160, height: 784))
    controller.previewPanelUserResize(dock.windowID)
    test.check(test.near(controller.panelWidth(for: a), 160), "fixture: the live preview moves the saved width")

    _ = fixture.updateDisplayContexts(to: [b])
    test.check(!fixture.hasActiveDrags, "a lost display cancels the resize gesture")
    test.check(
        test.near(controller.panelWidth(for: a), 600),
        "the cancelled resize writes the pre-gesture width back under the gesture display"
    )

    let returned = MonitorInfo(id: 911, workArea: a.workArea, frame: a.frame, uuid: a.uuid)
    _ = fixture.updateDisplayContexts(to: [b, returned])
    test.check(
        test.near(controller.panelWidth(for: returned), 600),
        "the restored width follows the display to its new runtime id"
    )
}

/// A docked window whose frame never lands reports its give-up; destroying the window
/// forgets the record, frees the slot and drops the report.
func deliveryPanelDestroyDropsGiveUp(_ test: inout SelfTest) {
    let monitor = panelSuiteDisplay(913, x: 109_000)
    let laneClock = ManualLaneClock()
    let fixture = RegionKernelFixture(monitors: [monitor], config: Config(), laneClock: laneClock)
    let controller = panel(fixture)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    let id: WindowId = 999_101
    let record = panelSuiteRecord(id, on: monitor, space: 7, pid: 999_100)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)

    fixture.relayout(monitor, animated: false)
    SelfTest.settle(laneClock, pids: [999_100])
    test.check(
        fixture.gaveUpWrites == [id],
        "a docked window whose frame never lands reports its give-up"
    )

    controller.panelWindowDestroyed(id)
    test.check(
        fixture.record(id) == nil && controller.panel?.windows[0] == nil,
        "the dock destroy path forgets the record and frees its slot"
    )
    test.check(
        fixture.gaveUpWrites == [],
        "destroying the docked window drops its give-up report"
    )
}

/// The record going drops the give-up with it, so the rebuilt window starts clean.
func deliveryRebuiltPanelWindowDropsGiveUp(_ test: inout SelfTest) {
    let monitor = panelSuiteDisplay(914, x: 110_000)
    let laneClock = ManualLaneClock()
    let fixture = RegionKernelFixture(monitors: [monitor], config: Config(), laneClock: laneClock)
    let controller = panel(fixture)
    fixture.activeSpaceID = 7
    fixture.spaceOfDisplay = [monitor.id: 7]
    let pid: pid_t = 999_200
    let id: WindowId = 999_201
    let record = panelSuiteRecord(id, on: monitor, space: 7, pid: pid)
    fixture.register(record)
    controller.panel = PanelState(windows: [0: id], selected: 0, open: true)

    fixture.relayout(monitor, animated: false)
    SelfTest.settle(laneClock, pids: [pid])
    test.check(
        fixture.gaveUpWrites == [id],
        "a rebuilt docked window's frame never lands and reports its give-up"
    )

    fixture.forgetRecord(id)
    let rebuilt = panelSuiteRecord(id, on: monitor, space: 7, pid: pid)
    fixture.register(rebuilt)
    test.check(
        controller.panel?.windows[0] == id && fixture.gaveUpWrites == [],
        "the record forget drops the give-up with the record"
    )
}

/// The plugin claims the region in its construction: a kernel that loads it has an owner for
/// its region, a second copy of it claims nothing and runs harmlessly, and what it owned
/// goes when it resigns.
func panelPluginClaimsTheRegion(_ test: inout SelfTest) {
    let monitor = SelfTest.isolatedDisplay(928, x: 928_000)
    let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
    let context = PluginContext(
        config: Config(), host: fixture.host, settings: PluginSettings.fixture([:], plugin: "panel"),
        stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    )
    let feature = fixture.construct { Feature(context: context) }
    guard let controller = feature.controller else {
        test.check(false, "the plugin's construction claims the region")
        return
    }
    test.check(
        controller.source === fixture.claimedSource,
        "the plugin's controller reads the kernel through the source its claim answered"
    )
    test.check(
        fixture.regionReservation == nil && fixture.region.regionStatus == nil,
        "a config without slots reserves nothing"
    )
    test.check(fixture.claim(ScriptedRegion()) == nil, "the region has an owner: the plugin's")

    let second = fixture.construct { Feature(context: context) }
    test.check(second.controller == nil, "a second copy of the plugin finds an owner and claims nothing")
    test.check(
        Feature.commands[0].run(second, ["on"]).error == "panel: another plugin holds the region",
        "the command of a plugin that holds no region says so"
    )
    second.start()
    second.reload(context: context)
    second.stop()

    feature.start()
    feature.reload(context: context)
    test.check(!feature.stripVisible, "a config without slots shows no strip")
    feature.stop()
    fixture.resign(controller)
    test.check(
        fixture.regionIsVacant && fixture.claim(ScriptedRegion()) != nil && !feature.stripVisible,
        "resigned, the region is vacant and can be claimed again, and the stopped plugin shows no strip"
    )
}

/// The panel reads the kernel's configuration through its source, so a reload finds it current,
/// and the daemon's reload hands the plugin its own section before the kernel asks what it
/// holds: a reload that leaves no slot ends the dock.
func panelReloadFindsTheNewSlots(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1,
        workArea: Box(x: 0, y: 0, width: 1000, height: 800),
        frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    let kitty = PanelApp(
        bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
    func config(_ apps: [PanelApp]) -> PanelTestConfig {
        var config = PanelTestConfig()
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = apps
        return config
    }
    let two = config([kitty])
    let fixture = RegionKernelFixture(monitors: [monitor], config: two.core)
    func context(_ config: PanelTestConfig) -> PluginContext {
        PluginContext(
            config: config.core, host: fixture.host, settings: config.file.pluginSettings(for: "panel"),
            stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        )
    }
    let feature = fixture.construct { Feature(context: context(two)) }
    guard let controller = feature.controller else {
        test.check(false, "fixture: the plugin holds the region")
        return
    }
    test.check(controller.settings.apps == [kitty], "the plugin read its slots from its section when it was built")
    fixture.register(SelfTest.record(
        windowID: WindowId(13), pid: 111, ownerName: "kitty", title: "overflow-panel",
        classification: .tiled, frame: Box(x: 660, y: 8, width: 332, height: 784)))
    test.check(controller.adoptPanelWindowsIfVacant(), "fixture: the marked window docks")
    test.check(fixture.regionReservation != nil, "fixture: the dock reserves its strip")

    var wider = config([kitty])
    wider.innerGap = 30
    wider.outerGap = 2
    _ = fixture.reload(wider.file, plugins: [("panel", feature, fixture.host)])
    test.check(
        controller.panelReservedWidth(for: monitor) == 330
            && controller.panelFrame(for: monitor) == Box(x: 1000 - 2 - 300, y: 2, width: 300, height: 800 - 4)
            && fixture.tilingArea(for: monitor).width == 1000 - 2 * 2 - 330,
        "a reload that changes the kernel's gaps reaches the owner through its source: the reserved width and the dock frame move, and the layout beside the dock narrows (\(controller.panelReservedWidth(for: monitor)), \(controller.panelFrame(for: monitor)), tiling area \(fixture.tilingArea(for: monitor)))"
    )
    _ = fixture.reload(two.file, plugins: [("panel", feature, fixture.host)])

    let none = config([])
    let cursors = fixture.reload(none.file, plugins: [("panel", feature, fixture.host)])
    test.check(cursors.count == 1 && cursors[0].report.isEmpty, "the reload answers the plugin's cursor, with nothing to report")
    test.check(
        controller.settings.apps.isEmpty && fixture.regionReservation == nil && controller.panel == nil,
        "the plugin reads the new file before the kernel's own reload asks it what it holds: a reload that leaves no slot ends the dock"
    )
}

/// The panel's settings come from its section: the keys with their ranges, and one table per
/// slot. A value that is not a finite number, or outside its range, keeps the default and is
/// reported; a slot that names no app is dropped and reported at its header; a key or a table
/// the plugin does not read is reported.
func panelSettingsReadTheSection(_ test: inout SelfTest) {
    let settings = PanelSettings(PluginSettings.fixture(
        ["width-fraction": "0.5", "width": "300"],
        tables: [
            ("app.1", ["bundle-identifier": "\"com.vivaldi.Vivaldi\"", "launch-argument": "\"--app=panel\""]),
            ("app.2", ["owner-name": "\"kitty\"", "title-contains": "\"overflow-panel\""]),
            ("app.3", ["title-contains": "\"only a title\""]),
        ],
        plugin: "panel"))
    test.check(
        settings == PanelSettings(apps: [
            PanelApp(bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "", titleContains: "", launchArgument: "--app=panel"),
            PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
        ], widthFraction: 0.5, width: 300),
        "the keys and the slots read in file order; a slot with neither a bundle identifier nor an owner name is dropped"
    )
    for value in ["nan", "inf", "-inf", "1e999", "100", "5000"] {
        let narrow = PluginSettings.fixture(["width": value], plugin: "panel")
        let read = PanelSettings(narrow)
        test.check(
            read.width == 420 && !narrow.report.isEmpty, "a width that is not a finite number inside 160...4096 keeps its default and is reported: \(value)")
    }
    for value in ["nan", "inf", "0.7", "-0.1"] {
        let wide = PluginSettings.fixture(["width-fraction": value], plugin: "panel")
        let read = PanelSettings(wide)
        test.check(
            read.widthFraction == 0.25 && !wide.report.isEmpty, "a width fraction that is not 0 or inside (0, 0.6] keeps its default and is reported: \(value)")
    }
    test.check(PanelSettings(PluginSettings.fixture(["width-fraction": "0"], plugin: "panel")).widthFraction == 0, "a width fraction of 0 is the absolute width")

    for section in ["plugin.panel", "panel"] {
        let grouped = Config.parse(
            "[\(section)]\nwidth = 420\n[\(section).app]\n[\(section).app.1]\nowner-name = \"kitty\"\n[\(section).app.2]\nowner-name = \"Vivaldi\""
        )
        let groupedSettings = grouped.pluginSettings(for: "panel")
        let read = PanelSettings(groupedSettings)
        test.check(
            read == PanelSettings(apps: [PanelApp(bundleIdentifier: "", ownerName: "kitty", titleContains: "", launchArgument: ""),
                                         PanelApp(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")],
                                  widthFraction: 0.25, width: 420)
                && groupedSettings.report.map(\.description)
                    == ["line 3, [\(section).app]: the section has no app matcher (bundle-identifier or owner-name); the slot is dropped"],
            "a file that names [\(section).app] above its slots reads the slots under it; the empty table above them is no slot and is reported"
        )
    }

    let outOfRange = PluginSettings.fixture(["width": "100"], tables: [("app.1", ["title-contains": "\"x\""])], plugin: "panel")
    let dropped = PanelSettings(outOfRange)
    test.check(
        dropped == PanelSettings() && outOfRange.report.map(\.description) == [
            "line 2, [plugin.panel]: `width` = 100 is outside 160...4096; the key keeps its default",
            "line 3, [plugin.panel.app.1]: the section has no app matcher (bundle-identifier or owner-name); the slot is dropped",
        ],
        "an out-of-range key is reported at its line with its value and its bounds, and a dropped slot at its table's header"
    )

    let unread = PluginSettings.fixture(
        ["width": "300", "button-width": "6"], tables: [("app.1", ["owner-name": "\"Vivaldi\""]), ("button.1", ["label": "\"x\""])],
        plugin: "panel")
    _ = PanelSettings(unread)
    test.check(
        unread.report.map(\.description) == [
            "line 2, [plugin.panel]: key `button-width` was not read",
            "line 6, [plugin.panel.button.1]: table [plugin.panel.button.1] was not read",
        ],
        "a key or a table of the panel's section that the plugin does not read is reported once"
    )
}
