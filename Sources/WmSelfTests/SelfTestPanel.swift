@testable import WmCore
import AppKit
import CoreGraphics
import Foundation


private final class PanelLaunchCounter {
    var count = 0
}

extension RegionKernelFixture {
    /// A panel on this kernel, as the Panel plugin builds one: it reads the kernel's
    /// configuration, and no app is running until the test says so.
    func panel() -> PanelController {
        claim { PanelController(source: $0, config: { [unowned self] in self.configuration }, appIsRunning: { _ in false }) }!
    }
}

/// A kernel with recorded deadlines and a panel claimed on it; nothing in it waits for time.
func panelTimedFixture(
    monitors: [MonitorInfo], config: Config = Config()
) -> (fixture: RegionKernelFixture, controller: PanelController, deadlines: RecordingDeadlines) {
    let fixture = RegionKernelFixture(monitors: monitors, config: config, deadlines: RecordingDeadlines())
    return (fixture, fixture.panel(), fixture.deadlines)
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

func budgetConfig() -> Config {
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        return config
    }

func budgetWindow(_ id: Int) -> WindowRecord {
        let element = AXUIElementCreateSystemWide()
        return WindowRecord(
            windowID: WindowId(id),
            pid: 111,
            element: element,
            appElement: element,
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
    let element = AXUIElementCreateApplication(pid)
    let record = WindowRecord(
        windowID: id, pid: pid, element: element, appElement: element, ownerName: owner, title: title,
        classification: .tiled,
        frame: frame ?? Box(x: monitor.frame.x + 100, y: monitor.frame.y + 100, width: 400, height: 400))
    record.spaceID = space
    return record
}

private func panelSuiteDisplay(_ id: MonitorId, x: Double) -> MonitorInfo {
    MonitorInfo(
        id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800), frame: Box(x: x, y: 0, width: 1000, height: 800))
}

extension SelfTest {
    mutating func panelRecordMatchingRules() {
        let element = AXUIElementCreateSystemWide()
        func record(owner: String) -> WindowRecord {
            WindowRecord(
                windowID: WindowId(1),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: owner,
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        }
        check(
            !PanelController.panelRecordMatches(
                record: record(owner: "Vivaldi"),
                bundleIdentifier: "com.vivaldi.Vivaldi",
                ownerName: ""
            ),
            "bundle-id-only config never matches a window without a bundle id"
        )
        check(
            PanelController.panelRecordMatches(
                record: record(owner: "Vivaldi"),
                bundleIdentifier: "com.vivaldi.Vivaldi",
                ownerName: "Vivaldi"
            ),
            "owner-name fallback matches the window-server owner"
        )
        check(
            !PanelController.panelRecordMatches(
                record: record(owner: "kitty"),
                bundleIdentifier: "",
                ownerName: "Vivaldi"
            ),
            "owner-name mismatch does not match"
        )
        check(
            !PanelController.panelRecordMatches(
                record: record(owner: "kitty"),
                bundleIdentifier: "",
                ownerName: ""
            ),
            "empty config (disabled panel) matches nothing"
        )
    }

    mutating func panelWaitsForALateTitleMarker() {
        var config = Config()
        config.animationDurationMs = 0
        config.innerGap = 8
        config.outerGap = 8
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""
            )
        ]
        let display = Self.isolatedDisplay(911, x: 300_000)
        let element = AXUIElementCreateApplication(993_002)
        func launchWindow(_ id: WindowId) -> WindowRecord {
            let record = WindowRecord(
                windowID: id,
                pid: 993_002,
                element: element,
                appElement: element,
                ownerName: "kitty",
                title: "",
                classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            record.spaceID = 7
            return record
        }

        let fixture = RegionKernelFixture(monitors: [display], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7]
        let launched = launchWindow(WindowId(9_910_001))
        fixture.register(launched)
        controller.panelLaunchPending = true
        fixture.newcomer(launched)
        check(
            fixture.tiledAssignment(of: launched.windowID) == nil
                && fixture.regionHolds(launched.windowID),
            "a panel window that reports its title after mapping waits instead of tiling as a column"
        )
        launched.title = "overflow-panel"
        fixture.titleKnown(launched.windowID)
        check(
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
        check(
            silentEngineFixture.regionHolds(silent.windowID),
            "fixture: a title-less panel window waits on its grace deadline"
        )
        check(timed.deadlines.armedDelays.last == PanelController.panelTitleGraceSeconds,
              "fixture: the wait for a title is one deadline of the grace period")
        timed.deadlines.fireAll()
        check(
            !silentEngineFixture.regionHolds(silent.windowID)
                && silentEngineFixture.tiledAssignment(of: silent.windowID) != nil,
            "a title that never arrives falls back to a normal column after the grace deadline"
        )
    }

    /// The kernel keeps every claim the panel makes while a transition runs and hands them
    /// over once it ends; a claim the panel can no longer honour is dropped there.
    mutating func panelClaimsWaitForTheTransition() {
        var config = Config()
        config.animationDurationMs = 0
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(912, x: 310_000)
        let fixture = RegionKernelFixture(monitors: [display], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7]
        let element = AXUIElementCreateApplication(993_003)
        func launchWindow(_ id: WindowId) -> WindowRecord {
            let record = WindowRecord(
                windowID: id,
                pid: 993_003,
                element: element,
                appElement: element,
                ownerName: "kitty",
                title: "overflow-panel",
                classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            record.spaceID = 7
            return record
        }
        let first = launchWindow(WindowId(9_920_001))
        let second = launchWindow(WindowId(9_920_002))
        let third = launchWindow(WindowId(9_920_003))
        fixture.register(first)
        fixture.register(second)
        fixture.register(third)
        fixture.transitionExtension = ScriptedTransitions()
        fixture.holdTransition([third.windowID], on: display.id)
        for record in [first, second, third] { fixture.newcomer(record) }
        check(
            fixture.pendingRegionClaims == [first.windowID, second.windowID, third.windowID]
                && [first, second, third].allSatisfy { fixture.assignment(of: $0.windowID) == nil },
            "three panel windows seen during a transition wait without taking a column"
        )
        fixture.stopTransitions(on: display.id)
        fixture.drainPendingAdoptions(on: display.id)
        check(
            controller.isPanelWindow(first.windowID) && controller.isPanelWindow(second.windowID)
                && fixture.pendingRegionClaims.isEmpty,
            "once the transition ends every waiting claim the panel can honour docks"
        )
        check(
            !controller.isPanelWindow(third.windowID) && fixture.assignment(of: third.windowID) != nil,
            "a waiting claim with no free slot is not forced into the dock: the window takes a column"
        )
    }

    /// An owner that docks nothing answers so: no monitor, no reservation, no windows and no
    /// cover, and the kernel lays the whole work area out and owns none of the windows.
    mutating func regionAnswersWithoutADock() {
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(914, x: 330_000)
        let fixture = RegionKernelFixture(monitors: [display], config: config)
        let controller = fixture.panel()
        controller.panelLaunch = { _, _ in }
        let element = AXUIElementCreateApplication(993_004)
        let dock = WindowRecord(
            windowID: WindowId(9_930_001), pid: 993_004, element: element, appElement: element,
            ownerName: "kitty", title: "overflow-panel", classification: .tiled,
            frame: Box(x: 330_000 + 660, y: 8, width: 332, height: 784)
        )
        dock.offScreen = false
        fixture.register(dock)
        check(
            fixture.region.regionMonitor == nil && fixture.region.regionReservation == nil
                && fixture.region.regionWindows.isEmpty && fixture.heldRegionWindows.isEmpty
                && fixture.region.cover(of: display.workArea, on: display) == nil
                && !fixture.isOwned(dock.windowID),
            "an owner that docks nothing answers nothing"
        )
        check(
            near(fixture.tilingArea(for: display).width, display.workArea.width - 2 * config.outerGap),
            "the kernel lays the whole work area out while nothing is docked"
        )
        check(controller.setPanel(.on), "fixture: the dock opens on the window's display")
        check(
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
    mutating func regionClaimsWaitOnTheWindowsDisplay() {
        var config = Config()
        config.animationDurationMs = 0
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let dockDisplay = Self.isolatedDisplay(915, x: 340_000)
        let farDisplay = Self.isolatedDisplay(916, x: 500_000)
        let fixture = RegionKernelFixture(monitors: [dockDisplay, farDisplay], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [dockDisplay.id: 7, farDisplay.id: 7]
        controller.panelLaunch = { _, _ in }
        let element = AXUIElementCreateApplication(993_005)
        func window(_ id: WindowId, on display: MonitorInfo) -> WindowRecord {
            let record = WindowRecord(
                windowID: id, pid: 993_005, element: element, appElement: element,
                ownerName: "kitty", title: "overflow-panel", classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            return record
        }
        let docked = window(WindowId(9_940_001), on: dockDisplay)
        fixture.register(docked)
        check(controller.setPanel(.on), "fixture: the dock opens on the first display")
        check(fixture.region.regionMonitor == dockDisplay.id, "fixture: the region is docked away from the second display")

        let late = window(WindowId(9_940_002), on: farDisplay)
        fixture.register(late)
        fixture.transitionExtension = ScriptedTransitions()
        fixture.holdTransition([late.windowID], on: farDisplay.id)
        fixture.newcomer(late, titleKnown: false)
        fixture.titleKnown(late.windowID)
        check(
            fixture.pendingRegionClaims == [late.windowID] && !controller.isPanelWindow(late.windowID),
            "a title that ends its wait during a slide on the window's display defers the claim"
        )
        fixture.stopTransitions(on: farDisplay.id)
        fixture.drainPendingAdoptions(on: farDisplay.id)
        check(
            controller.isPanelWindow(late.windowID) && fixture.pendingRegionClaims.isEmpty,
            "the publication of the window's display drains the claim"
        )
    }

    /// A pass claims a vacant slot from a window the panel is entitled to; a quiet tick does
    /// not, and a window without a marker waits for the user's explicit request.
    mutating func panelVacantClaims() {
        let display = Self.isolatedDisplay(913, x: 320_000)
        func markedConfig(_ marker: String) -> Config {
            var config = Config()
            config.animationDurationMs = 0
            config.panel.apps = [
                Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: marker, launchArgument: "")
            ]
            return config
        }
        func scanWindow(_ id: WindowId, title: String) -> WindowRecord {
            let element = AXUIElementCreateApplication(993_004)
            let record = WindowRecord(
                windowID: id,
                pid: 993_004,
                element: element,
                appElement: element,
                ownerName: "kitty",
                title: title,
                classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            record.spaceID = 7
            return record
        }
        let markedFixture = RegionKernelFixture(monitors: [display], config: markedConfig("overflow-panel"))
        let markedController = markedFixture.panel()
        markedFixture.activeSpaceID = 7
        markedFixture.spaceOfDisplay = [display.id: 7]
        let marker = scanWindow(WindowId(9_930_001), title: "overflow-panel")
        markedFixture.register(marker)
        markedFixture.region.settle(now: markedFixture.clock(), changed: false, locations: nil)
        check(!markedController.isPanelWindow(marker.windowID), "a tick that found nothing changed claims no window")
        markedFixture.region.settle(now: markedFixture.clock(), changed: true, locations: nil)
        check(markedController.isPanelWindow(marker.windowID), "a pass claims the vacant slot from a marked window")

        let plainFixture = RegionKernelFixture(monitors: [display], config: markedConfig(""))
        let plainController = plainFixture.panel()
        plainFixture.activeSpaceID = 7
        plainFixture.spaceOfDisplay = [display.id: 7]
        let unmarked = scanWindow(WindowId(9_930_002), title: "")
        plainFixture.register(unmarked)
        plainFixture.region.settle(now: plainFixture.clock(), changed: true, locations: nil)
        check(!plainController.isPanelWindow(unmarked.windowID), "a pass leaves an unmarked window alone")
        plainFixture.region.claimVacant(explicit: true, locations: nil)
        check(plainController.isPanelWindow(unmarked.windowID), "the user's request claims it")
    }

    /// The owner answers a resize's origin when the gesture begins and the kernel puts the
    /// region back before each preview and on a cancelled gesture; no gesture, no restore.
    mutating func panelResizeKeepsItsOrigin() {
        var config = Config()
        config.animationDurationMs = 0
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(914, x: 330_000)
        let fixture = RegionKernelFixture(monitors: [display], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7]
        let element = AXUIElementCreateApplication(993_005)
        let record = WindowRecord(
            windowID: WindowId(9_940_001),
            pid: 993_005,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "overflow-panel",
            classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        record.offScreen = false
        record.spaceID = 7
        fixture.register(record)
        fixture.newcomer(record)
        controller.setPanel(.on)
        check(controller.panelSelectedWindow() == record.windowID, "fixture: the panel shows the window")
        let dockWidth = controller.panelWidth(for: display)

        fixture.beginResize(record.windowID)
        record.frame.width = dockWidth + 120
        fixture.region.resizePreviewed(record.windowID)
        let previewed = controller.panelWidth(for: display)
        check(previewed > dockWidth, "a preview of the user's resize widens the dock")
        fixture.cancelContext(on: display.id)
        check(controller.panelWidth(for: display) == dockWidth, "a cancelled gesture puts the width back")

        record.frame.width = dockWidth + 120
        fixture.region.resizePreviewed(record.windowID)
        let unbegun = controller.panelWidth(for: display)
        fixture.cancelContext(on: display.id)
        check(unbegun > dockWidth && controller.panelWidth(for: display) == unbegun,
              "without a begun gesture there is no origin to restore")
    }

    /// The kernel archives the owner's context state untouched and hands it back on install:
    /// a dock archived on its monitor returns with its width, a context of another monitor
    /// brings no dock and no width.
    mutating func panelContextRoundTrips() {
        var config = Config()
        config.animationDurationMs = 0
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(915, x: 340_000)
        let other = Self.isolatedDisplay(916, x: 350_000)
        let fixture = RegionKernelFixture(monitors: [display, other], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7, other.id: 7]
        let element = AXUIElementCreateApplication(993_006)
        let record = WindowRecord(
            windowID: WindowId(9_950_001),
            pid: 993_006,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "overflow-panel",
            classification: .tiled,
            frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
        )
        record.offScreen = false
        record.spaceID = 7
        fixture.register(record)
        fixture.newcomer(record)
        controller.setPanel(.on)
        let width = controller.panelWidth(for: display)
        controller.panelWidthsByDisplay[display.display] = width + 100

        let archived = fixture.archiveContext(of: display.id)
        controller.setPanel(.off)
        controller.clearPanel()
        check(controller.panel == nil, "fixture: the dock is gone")
        fixture.restoreContext(archived, on: display.id)
        check(controller.panel?.open == true && controller.panel?.windows[0] == record.windowID
              && controller.panelWidth(for: display) == width + 100,
              "the archived context brings the open dock and its width back")

        let bare = fixture.archiveContext(of: other.id)
        fixture.restoreContext(bare, on: display.id)
        check(controller.panel == nil && controller.panelWidth(for: display) != width + 100,
              "a context archived on another monitor carries neither dock nor width")
    }

    /// The button and the command reach the owner as `setOpen` and `cycle`; the kernel's
    /// observers hear every change, and a cycle on one slot selects nothing.
    mutating func panelCommandsThroughTheOwner() {
        func config(_ slots: Int) -> Config {
            var config = Config()
            config.animationDurationMs = 0
            config.panel.apps = (0..<slots).map { _ in
                Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
            }
            return config
        }
        func docked(_ fixture: RegionKernelFixture, _ controller: PanelController, _ ids: [WindowId]) -> [WindowRecord] {
            let element = AXUIElementCreateApplication(993_007)
            return ids.map { id in
                let record = WindowRecord(
                    windowID: id,
                    pid: 993_007,
                    element: element,
                    appElement: element,
                    ownerName: "kitty",
                    title: "overflow-panel",
                    classification: .tiled,
                    frame: Box(x: 320_100, y: 100, width: 300, height: 300)
                )
                record.offScreen = false
                record.spaceID = 7
                fixture.register(record)
                fixture.newcomer(record)
                return record
            }
        }
        let display = Self.isolatedDisplay(917, x: 320_000)
        let fixture = RegionKernelFixture(monitors: [display], config: config(2))
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7]
        docked(fixture, controller, [WindowId(9_960_001), WindowId(9_960_002)])
        var changes = 0
        fixture.regionChanged.add { changes += 1 }
        check(controller.panel?.open != true, "fixture: the dock is closed")
        fixture.region.setOpen(.toggle)
        check(controller.panel?.open == true && changes > 0, "a toggle opens the dock and tells the observers")
        let before = changes
        fixture.region.cycle(1)
        check(controller.panel?.selected == 1 && changes > before, "a cycle selects the next slot and tells them too")
        fixture.region.setOpen(.off)
        check(controller.panel?.open == false, "off closes it")

        let singleFixture = RegionKernelFixture(monitors: [display], config: config(1))
        let singleController = singleFixture.panel()
        singleFixture.activeSpaceID = 7
        singleFixture.spaceOfDisplay = [display.id: 7]
        docked(singleFixture, singleController, [WindowId(9_960_003)])
        singleFixture.region.setOpen(.toggle)
        singleFixture.region.cycle(1)
        check(singleController.panel?.selected == 0, "a cycle on one slot keeps it selected")
    }

    mutating func panelButtonGeometry() {
        check(
            near(SidePanelButtonController.pillWidth(innerGap: 8), 8),
            "pill width equals the inner gap (window-to-window space)"
        )
        check(
            near(SidePanelButtonController.pillWidth(innerGap: 0), 1),
            "gapless configs keep a 1pt minimum pill"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 8, outerGap: 8), 8),
            "default gaps: pill and hit zone coincide at the gap width"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 12, outerGap: 8), 12),
            "a pill wider than the outer gap keeps its own width"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 6, outerGap: 40), 20),
            "oversized gaps cap the invisible zone"
        )
        check(
            near(
                SidePanelButtonController.stripHeight(workAreaHeight: 900),
                876
            ),
            "strip spans the full work area minus end margins"
        )
        check(
            near(SidePanelButtonController.stripHeight(workAreaHeight: 300), 276),
            "short screens keep the full-height strip"
        )
        check(
            near(SidePanelButtonController.stripHeight(workAreaHeight: 100), 120),
            "degenerate heights clamp to a usable minimum"
        )
    }

    mutating func panelSlideCoverGeometry() {
        let workArea = Box(x: 0, y: 0, width: 1000, height: 800)
        check(
            near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: nil).width, 1000),
            "closed dock keeps the full work-area cover"
        )
        check(
            near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).width, 742)
                && near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).x, 0),
            "open dock clamps the cover's right edge to the dock's left edge"
        )
        check(
            near(PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: 50).width, 1000),
            "floored dock width keeps the full work-area cover"
        )
        let offset = Box(x: 100, y: 20, width: 1000, height: 800)
        check(
            near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).width, 742)
                && near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).x, 100)
                && near(PanelController.slideCoverRegion(workArea: offset, dockLeftEdge: 842).y, 20),
            "offset monitors keep their origin; only the width shrinks"
        )
    }

    mutating func panelFrameGeometry() {
        let frame = PanelController.panelFrame(
            workArea: Box(x: 100, y: 20, width: 1000, height: 800),
            outerGap: 8,
            width: 420
        )
        check(
            near(frame.x, 100 + 1000 - 8 - 420) && near(frame.y, 28)
                && near(frame.width, 420) && near(frame.height, 784),
            "panel frame docks against the inset right edge at full inset height"
        )
        let degenerate = PanelController.panelFrame(
            workArea: Box(x: 0, y: 0, width: 100, height: 100),
            outerGap: 60,
            width: 420
        )
        check(degenerate.height >= 1, "panel frame keeps a positive height on tiny work areas")
    }

    mutating func panelWidthFractionRules() {
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0.25, absolute: 420),
                378
            ),
            "fraction width is one quarter of the work area"
        )
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0, absolute: 420),
                420
            ),
            "zero fraction selects the absolute width"
        )
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 500, fraction: 0.25, absolute: 420),
                160
            ),
            "tiny screens clamp to the minimum usable dock width"
        )
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 5000, fraction: 0.6, absolute: 420),
                3000
            ),
            "wide screens respect the configured fraction up to the clamp"
        )
    }

    mutating func panelConfiguredWidthRules() {
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 4096),
                PanelController.clampedPanelWidth(4096, workAreaWidth: 1920)
            ),
            "an absolute width wider than the work area answers the drag band"
        )
        check(
            near(
                PanelController.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 300),
                300
            ),
            "an absolute width inside the drag band answers itself"
        )
    }

    mutating func panelTilingReservation() {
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
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor, other], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        fixture.register(
            WindowRecord(
                windowID: WindowId(1),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "kitty",
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        )
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: fixture.modelPolicy())

        let plain = fixture.tilingArea(for: monitor)
        check(
            near(plain.width, 1000 - 16) && near(plain.x, 8),
            "vacant dock reserves nothing"
        )

        controller.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: false)
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16),
            "closed dock reserves nothing"
        )
        check(
            controller.slideCoverRegion(for: monitor) == nil,
            "a closed dock needs no slide cover"
        )

        controller.panel?.open = true
        let reserved = fixture.tilingArea(for: monitor)
        check(
            near(reserved.width, 1000 - 16 - 300 - 8) && near(reserved.x, 8),
            "open dock subtracts panel width + inner gap from the tiling area"
        )
        check(
            near(fixture.tilingArea(for: other).width, 800 - 16),
            "only the dock-owning monitor reserves"
        )
        check(
            controller.slideCoverRegion(for: monitor).map { near($0.x + $0.width, controller.panelFrame(for: monitor).x) } == true,
            "open dock's slide cover ends at the dock frame's left edge"
        )
        check(
            controller.slideCoverRegion(for: other) == nil,
            "only the dock-owning monitor has a slide cover"
        )

        let single = fixture.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(1)]
        check(
            single != nil && near(single!.width, reserved.width) && near(single!.height, reserved.height),
            "a single window fills the narrowed tiling area exactly"
        )

        controller.panelWindowDestroyed(WindowId(99))
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "destroying the shown docked window while open keeps the reservation (recovery holds it)"
        )
        check(
            controller.panel?.open == true && controller.panelContentSince != nil,
            "destroy-while-open leaves the dock open with recovery in flight"
        )
        controller.panelRecoverySweep(now: (controller.panelContentSince ?? 0) + 16)
        check(
            controller.panel?.open != true,
            "the give-up sweep closes the dock once the recovery timeout passes"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16),
            "the give-up sweep releases the tiling area back to full width"
        )
    }

    mutating func panelContentRecovery() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        func vivaldi(_ id: WindowId, frame: Box) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: frame
            )
        }
        fixture.register(vivaldi(WindowId(10), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(controller.setPanel(.on), "fixture docks and opens the panel")
        check(controller.panelSelectedWindow() == WindowId(10), "fixture baseline: the shown slot holds a window")

        controller.panelWindowDestroyed(WindowId(10))
        check(
            controller.panel?.open == true && controller.panelContentSince != nil,
            "destroy of the shown window while open keeps the dock open with recovery in flight"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "the reservation holds while recovery is in flight"
        )

        let replacement = vivaldi(WindowId(12), frame: Box(x: 100, y: 100, width: 300, height: 400))
        fixture.register(replacement)
        check(controller.adoptPanel(replacement), "a new matching record docks into the vacant shown slot")
        check(
            controller.panelContentSince == nil && controller.panelSelectedWindow() == WindowId(12),
            "adoption clears the recovery and becomes the shown dock content"
        )

        controller.setPanel(.off)
        fixture.unregister(WindowId(12))
        controller.panelWindowDestroyed(WindowId(12))
        check(
            controller.panelContentSince == nil && controller.panel?.open != true,
            "destroy while closed starts no recovery (the dock stays closed)"
        )
        check(controller.panelSelectedWindow() == nil, "destroy while closed frees the slot")

        fixture.register(vivaldi(WindowId(14), frame: Box(x: 999, y: 799, width: 300, height: 784)))
        check(controller.setPanel(.on), "fixture re-opens the dock")
        check(controller.panelSelectedWindow() == WindowId(14), "fixture baseline: the re-opened dock holds content")
        controller.panelContentSince = CFAbsoluteTimeGetCurrent()
        controller.panelRefillDueNow()
        check(
            controller.panelContentSince == nil && controller.panelLaunchPending == false,
            "a refill firing on an occupied shown slot clears the recovery and launches nothing"
        )

        controller.panelWindowDestroyed(WindowId(14))
        let since = controller.panelContentSince ?? 0
        controller.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout - 1)
        check(
            controller.panel?.open == true && controller.panelContentSince != nil,
            "the give-up sweep is a no-op before the recovery timeout"
        )
        controller.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout)
        check(
            controller.panel?.open != true,
            "the give-up sweep closes the dock at the recovery timeout"
        )
        check(
            controller.panelContentSince == nil && controller.panelLaunchPending == false,
            "the give-up sweep clears the recovery and launch flags"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16),
            "the given-up dock releases the tiling area back to full width"
        )

        check(
            near(PanelController.panelRefillDelay(appRunning: true), 1.5)
                && near(PanelController.panelRefillDelay(appRunning: false), 5.0),
            "refill delay is 1.5s with the app running and 5.0s after a quit or update"
        )

        var twoSlot = config
        twoSlot.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: ""),
            Config.PanelAppConfig(
                bundleIdentifier: "net.kovidgoyal.kitty", ownerName: "kitty", titleContains: "overflow-panel",
                launchArgument: ""
            ),
        ]
        let twoFixture = RegionKernelFixture(monitors: [monitor], config: twoSlot)
        let twoController = twoFixture.panel()
        twoController.panel = Engine.PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
        twoController.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
        twoController.cyclePanel(1)
        check(
            twoController.panel?.selected == 1 && twoController.panelContentSince != nil && twoController.panelLaunchPending,
            "cycling onto a vacant slot while open starts recovery"
        )

        fixture.unregister(WindowId(10))
        fixture.unregister(WindowId(14))
        fixture.register(vivaldi(WindowId(16), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(controller.setPanel(.on), "fixture re-opens the dock for the ghost sweep")
        check(controller.panelSelectedWindow() == WindowId(16), "fixture baseline: the re-opened dock holds the sweep subject")
        controller.sweepDeadPanelWindows(alive: [:])
        check(
            controller.panel?.open == true && controller.panelContentSince != nil && controller.panelSelectedWindow() == nil,
            "the ghost sweep frees a dead shown window into recovery while the dock stays open"
        )
        let resurrected = vivaldi(WindowId(17), frame: Box(x: 100, y: 100, width: 300, height: 400))
        fixture.register(resurrected)
        check(controller.adoptPanel(resurrected), "a replacement docks into the swept slot")
        controller.sweepDeadPanelWindows(alive: [WindowId(17): Box(x: 0, y: 0, width: 300, height: 800)])
        check(
            controller.panelSelectedWindow() == WindowId(17),
            "the ghost sweep keeps a window the server still lists"
        )
    }

    mutating func panelRefillSurvivesDisplayRebuild() {
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let element = AXUIElementCreateSystemWide()
        func dockWindow(_ id: WindowId, frame: Box) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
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
        check(firstController.setPanel(.on), "fixture docks and opens the dock for the rebuild")
        firstController.panelWindowDestroyed(WindowId(10))
        firstController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            firstController.panel?.open == true && firstController.panelContentSince != nil,
            "fixture: the destroyed dock window starts recovery with its refill pending"
        )
        check(engineTimers.armedDelays.last == 0, "fixture: the refill waits the test's zero delay")
        _ = firstFixture.updateDisplayContexts(to: [display(921, x: 300_000, width: 1200, height: 900)])
        fireRefillTimers()
        check(
            firstController.panelLaunchPending,
            "a display rebuild that keeps the dock's display keeps the pending refill"
        )
        let replacement = dockWindow(WindowId(11), frame: Box(x: 100, y: 100, width: 300, height: 400))
        firstFixture.register(replacement)
        let claimed = firstController.adoptPanelWindowsIfVacant()
        check(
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
        check(spaceEngineController.setPanel(.on), "fixture docks and opens the dock in Space 8")
        spaceEngineController.panelWindowDestroyed(WindowId(40))
        spaceEngineController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(spaceEngineController.panelContentSince != nil, "fixture: the dock starts recovery before leaving Space 8")
        check(spaceTimers.armedDelays.last == 0.05, "fixture: the refill waits the test's short delay")
        let armedBeforeAway = spaceTimers.armedDelays.count
        spaceEngineFixture.commitSpaceChange(to: 7, on: 925)
        fireRefillTimers()
        check(
            spaceTimers.armedDelays.count == armedBeforeAway + 1 && spaceEngineController.panelRefillDeadline != nil,
            "a fire while the dock's Space is away re-arms the deadline"
        )
        check(
            spaceEngineController.panelContentSince != nil && !spaceEngineController.panelLaunchPending
                && spaceEngineController.panelLaunchAttempts == 0,
            "a fire while the dock's Space is away launches nothing"
        )
        spaceEngineFixture.commitSpaceChange(to: 8, on: 925)
        fireRefillTimers()
        check(
            spaceEngineController.panelLaunchPending && spaceEngineController.panelLaunchAttempts == 1,
            "a native Space switch on the dock's display refills after returning inside the deadline"
        )
        let spaceReplacement = dockWindow(WindowId(41), frame: Box(x: 100, y: 100, width: 300, height: 400))
        spaceEngineFixture.register(spaceReplacement)
        let spaceClaimed = spaceEngineController.adoptPanelWindowsIfVacant()
        check(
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
        check(awayPastController.setPanel(.on), "fixture docks and opens the dock in Space 8 for the deadline case")
        awayPastController.panelWindowDestroyed(WindowId(45))
        awayPastController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        awayPastFixture.commitSpaceChange(to: 7, on: 926)
        awayPastController.panelContentSince = CFAbsoluteTimeGetCurrent() - PanelController.panelRecoveryTimeout - 1
        let armedBeforePast = awayTimers.armedDelays.count
        fireRefillTimers()
        check(
            awayPastController.panelContentSince != nil,
            "a fire past the deadline keeps the stamp for the sweep"
        )
        check(
            awayTimers.armedDelays.count == armedBeforePast,
            "a fire past the deadline arms nothing"
        )
        check(
            awayPastController.panelRefillDeadline == nil,
            "the away re-arm stops at the deadline"
        )
        awayPastFixture.commitSpaceChange(to: 8, on: 926)
        awayPastController.panelRecoverySweep(now: (awayPastController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
        check(
            awayPastController.panel?.open != true && !awayPastController.panelLaunchPending,
            "the sweep closes the dock that returned past the deadline"
        )

        let lostMade = kernel((display(922, x: 400_000)))
        let lostFixture = lostMade.fixture
        let lostController = lostMade.controller
        lostController.panelRefillDelayOverride = 0
        lostFixture.register(dockWindow(WindowId(20), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        lostController.panel = Engine.PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
        lostController.panelWindowDestroyed(WindowId(20))
        lostController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(lostController.panelContentSince != nil, "fixture: the second dock starts recovery")
        _ = lostFixture.updateDisplayContexts(to: [display(923, x: 401_000)])
        fireRefillTimers()
        check(
            !lostController.panelLaunchPending,
            "a display rebuild that moves the dock to another display does not refill"
        )
        lostController.panelRecoverySweep(now: (lostController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
        check(
            lostController.panel?.open != true,
            "the dock whose display disappeared still gives up at the recovery timeout"
        )

        let steadyMade = kernel((display(924, x: 500_000)))
        let steadyFixture = steadyMade.fixture
        let steadyController = steadyMade.controller
        steadyController.panelRefillDelayOverride = 0
        steadyFixture.register(dockWindow(WindowId(30), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        steadyController.panel = Engine.PanelState(windows: [0: WindowId(30)], selected: 0, open: true)
        _ = steadyFixture.updateDisplayContexts(to: [display(924, x: 500_000, width: 1200, height: 900)])
        fireRefillTimers()
        check(
            steadyController.panel?.open == true && steadyController.panel?.windows[0] == WindowId(30)
                && steadyController.panelContentSince == nil && !steadyController.panelLaunchPending,
            "a display rebuild with no dock recovery pending leaves the dock untouched"
        )

        let clearedMade = kernel((display(927, x: 800_000)))
        let clearedFixture = clearedMade.fixture
        let clearedController = clearedMade.controller
        clearedController.panelRefillDelayOverride = 0
        clearedFixture.register(dockWindow(WindowId(50), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(clearedController.setPanel(.on), "fixture docks and opens the dock for the cleared-recovery case")
        clearedController.panelWindowDestroyed(WindowId(50))
        clearedController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        clearedController.panelContentSince = nil
        fireRefillTimers()
        check(
            !clearedController.panelLaunchPending && clearedController.panel?.windows[0] == nil && clearedController.panelLaunchAttempts == 0,
            "a refill after the recovery was cleared launches nothing"
        )

        let twiceMade = kernel((display(928, x: 900_000)))
        let twiceFixture = twiceMade.fixture
        let twiceController = twiceMade.controller
        twiceController.panelRefillDelayOverride = 0
        twiceFixture.register(dockWindow(WindowId(60), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(twiceController.setPanel(.on), "fixture docks and opens the dock for the two-destroy case")
        twiceController.panelWindowDestroyed(WindowId(60))
        twiceFixture.register(dockWindow(WindowId(61), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        twiceController.panel?.windows[0] = WindowId(61)
        twiceController.panelWindowDestroyed(WindowId(61))
        twiceController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        let launchesBefore = twiceController.panelLaunchAttempts
        fireRefillTimers()
        check(
            twiceController.panelLaunchAttempts == launchesBefore + 1 && twiceController.panelLaunchPending,
            "two destroys arm one refill and launch once"
        )
    }

    mutating func panelRefillFiresAfterTheProductionDelay() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(925, x: 160_000)
        let timed = panelTimedFixture(monitors: [monitor], config: config)
        let fixture = timed.fixture
        let controller = timed.controller
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        controller.panelAppIsRunning = { _ in true }
        let pid: pid_t = 111
        let id: WindowId = 999_731
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        defer {
            fixture.forgetWrites(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        controller.panelWindowDestroyed(id)
        controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            controller.panelContentSince != nil && !controller.panelLaunchPending,
            "fixture: the destroyed shown window arms the production-delay refill"
        )
        check(
            timed.deadlines.armedDelays.last == PanelController.panelRefillDelay(appRunning: true),
            "fixture: the refill waits the production delay of a running app"
        )
        timed.deadlines.fireAll()
        check(
            controller.panelLaunchPending,
            "the production refill delay reaches the launch wait when it fires"
        )
    }

    mutating func panelSweepReadsTheWindowServerThroughTheSeam() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(926, x: 170_000)
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 999_800
        let id: WindowId = 999_801
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        fixture.readWindowServerFrames = { ids in
            ids.reduce(into: [WindowId: Box]()) { frames, window in
                frames[window] = record.frame
            }
        }
        defer {
            fixture.readWindowServerFrames = AXKernel.windowServerFrames
            fixture.forgetWrites(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        controller.sweepDeadPanelWindows()
        check(
            controller.panel?.windows[0] == id && fixture.record(id) != nil,
            "the dead-window sweep keeps a window the engine's window-server seam lists"
        )
        controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    }

    mutating func panelSpuriousDestroyKeepsTheLiveWindow() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(960, x: 120_000)
        let timed = panelTimedFixture(monitors: [monitor], config: config)
        let fixture = timed.fixture
        let controller = timed.controller
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 999_600
        let id: WindowId = 999_601
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)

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
        fixture.onWrite = { window, _, _ in
            lock.lock()
            defer { lock.unlock() }
            writes.append(window)
            return true
        }
        fixture.probeFrames = { _ in [:] }
        defer {
            fixture.onWrite = nil
            fixture.probeFrames = AXKernel.windowServerFrames
            fixture.forgetWrites(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        let applied = Box(x: 700, y: 8, width: 300, height: 784)
        fixture.noteAppliedFrame(applied, of: id)
        fixture.gaveUpWrites.insert(id)
        controller.panelWindowDied(id)
        check(
            fixture.record(id) != nil,
            "a spurious destroy keeps the live dock window's record"
        )
        check(
            controller.panel?.windows[0] == id,
            "a spurious destroy keeps the live id in its slot"
        )
        check(
            fixture.lastAppliedFrame(of: id) == applied,
            "a spurious destroy keeps the applied-frame memo"
        )
        check(timed.deadlines.armedDelays.isEmpty,
              "a destroy the live list overrules at once arms no grace")
        check(
            fixture.gaveUpWrites.contains(id) && fixture.record(id) != nil
                && controller.panel?.windows[0] == id,
            "a spurious destroy keeps the give-up with the live record and slot"
        )
        controller.togglePanelMaximize()
        let writeDeadline = Date().addingTimeInterval(2)
        while Date() < writeDeadline, written().isEmpty || fixture.gaveUpWrites.contains(id) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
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
        check(timed.deadlines.armedDelays.last == PanelController.panelDestroyGrace,
              "fixture: a destroy the live list does not overrule waits one grace")
        var probes = 0
        let liveList = fixture.readWindowServerFrames
        fixture.readWindowServerFrames = { ids in
            probes += 1
            return liveList(ids)
        }
        timed.deadlines.fireAll()
        check(probes == 1, "the grace asks the window server once when it fires")
        check(
            fixture.record(id) != nil && controller.panel?.windows[0] == id,
            "a grace overruled by the live list keeps the record and the slot"
        )
        check(
            fixture.lastAppliedFrame(of: id) == memoBeforeGrace && fixture.gaveUpWrites.contains(id),
            "a grace overruled by the live list keeps the memo and the give-up"
        )
        check(
            controller.panelContentSince == nil,
            "a grace overruled by the live list arms no refill"
        )

        fixture.readWindowServerFrames = { _ in [:] }
        fixture.gaveUpWrites.insert(id)
        let armedBeforeNotice = timed.deadlines.armedDelays.count
        controller.panelWindowDied(id)
        controller.panelWindowDied(id)
        check(
            timed.deadlines.armedDelays.count == armedBeforeNotice + 1,
            "a second destroy notice for the same window arms no second grace"
        )
        timed.deadlines.fireAll()
        check(
            fixture.record(id) == nil && controller.panel?.windows[0] == nil,
            "a real destroy still forgets the record and frees the slot"
        )
        check(
            fixture.lastAppliedFrame(of: id) == nil,
            "a real destroy still drops the applied-frame memo"
        )
        check(
            !fixture.gaveUpWrites.contains(id),
            "a real destroy still drops the give-up with the record"
        )

        controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    }

    mutating func panelCloseDropsThePendingRefill() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(961, x: 140_000)
        let timed = panelTimedFixture(monitors: [monitor], config: config)
        let fixture = timed.fixture
        let controller = timed.controller
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in }
        let pid: pid_t = 999_700
        let id: WindowId = 999_701
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        controller.panelRefillDelayOverride = 0
        defer {
            fixture.forgetWrites(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        controller.panelWindowDestroyed(id)
        check(
            controller.panelContentSince != nil && controller.panelRefillDeadline != nil,
            "fixture: the destroyed shown window arms a refill deadline"
        )
        controller.setPanel(.toggle)
        check(
            controller.panel?.open != true && controller.panelContentSince == nil,
            "closing the dock clears the refill stamp the deadline waits on"
        )
        check(controller.panelRefillDeadline == nil, "closing the dock ends the refill wait")
        let attempts = controller.panelLaunchAttempts
        timed.deadlines.fireAll()
        check(
            controller.panelRefillDeadline == nil && controller.panelLaunchAttempts == attempts,
            "nothing launches for the closed dock"
        )
    }

    /// The refill fills the slot that was lost, not the slot selected when it fires.
    mutating func panelRefillFillsTheLostSlot() {
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: ""),
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(918, x: 540_000)
        let timed = panelTimedFixture(monitors: [display], config: config)
        let fixture = timed.fixture
        let controller = timed.controller
        controller.panelLaunch = { _, _ in }
        let element = AXUIElementCreateApplication(993_007)
        func window(_ id: WindowId) -> WindowRecord {
            let record = WindowRecord(
                windowID: id, pid: 993_007, element: element, appElement: element,
                ownerName: "kitty", title: "overflow-panel", classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            return record
        }
        let first = window(WindowId(9_960_001))
        let second = window(WindowId(9_960_002))
        fixture.register(first)
        fixture.register(second)
        check(controller.setPanel(.on), "fixture: the dock opens with a window")
        check(
            controller.panel?.windows == [0: first.windowID, 1: second.windowID],
            "fixture: both slots hold a window"
        )
        controller.panelWindowDestroyed(first.windowID)
        controller.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        controller.cyclePanel(1)
        check(controller.panelSelectedWindow() == second.windowID, "fixture: the user selects the intact slot")
        let attempts = controller.panelLaunchAttempts
        timed.deadlines.fireAll()
        check(
            controller.panelLaunchAttempts == attempts + 1,
            "the refill launches for the lost slot while another is selected"
        )
    }

    /// A title wait ends with the window that began it: the kernel forgets the window, the
    /// grace is cancelled, and a window that reuses the id gets a grace of its own.
    mutating func panelTitleWaitEndsWithTheWindow() {
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        ]
        let display = Self.isolatedDisplay(917, x: 520_000)
        let timed = panelTimedFixture(monitors: [display], config: config)
        let fixture = timed.fixture
        let controller = timed.controller
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [display.id: 7]
        let element = AXUIElementCreateApplication(993_006)
        let id = WindowId(9_950_001)
        func titleless() -> WindowRecord {
            let record = WindowRecord(
                windowID: id, pid: 993_006, element: element, appElement: element,
                ownerName: "kitty", title: "", classification: .tiled,
                frame: Box(x: display.frame.x + 100, y: 100, width: 300, height: 300)
            )
            record.offScreen = false
            return record
        }
        let first = titleless()
        fixture.register(first)
        fixture.newcomer(first, titleKnown: false)
        check(
            fixture.regionHolds(id) && timed.deadlines.armedDelays == [PanelController.panelTitleGraceSeconds],
            "fixture: the first window waits for its title on the kernel's one grace"
        )
        fixture.forget(id)
        check(
            !fixture.regionHolds(id) && timed.deadlines.cancelled.count == 1,
            "forgetting the window ends its wait and cancels its grace"
        )
        let second = titleless()
        fixture.register(second)
        fixture.newcomer(second, titleKnown: false)
        check(
            timed.deadlines.armedDelays.count == 2
                && timed.deadlines.armedDelays.last == PanelController.panelTitleGraceSeconds,
            "fixture: a window that reuses the id arms a grace of its own"
        )
        timed.deadlines.fireOldest()
        check(
            timed.deadlines.firedOrder == [1] && fixture.tiledAssignment(of: id) != nil,
            "the cancelled grace stays quiet and the live one ends the new wait"
        )
    }

    mutating func panelLaunchThrottleYieldsToRecovery() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let element = AXUIElementCreateSystemWide()
        func vivaldi(_ id: WindowId) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        }
        let reserved: Double = 1000 - 16 - 300 - 8

        let churnFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let churnController = churnFixture.panel()
        check(!churnController.ensurePanelWindow(), "cold slot: an owner-name-only slot with no launch on record starts nothing")
        churnController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            churnController.ensurePanelWindow(),
            "a second toggle inside the launch throttle is answered by the launch still starting, not re-issued"
        )

        var launchable = config
        launchable.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let reopenFixture = RegionKernelFixture(monitors: [monitor], config: launchable)
        let reopenController = reopenFixture.panel()
        reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(reopenController.setPanel(.on), "fixture opens the dock on a slot with a launch in flight")
        reopenController.setPanel(.off)
        reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(reopenController.setPanel(.on), "fixture reopens the dock inside the throttle window")
        check(
            reopenController.panelSelectedWindow() == nil && reopenController.panelLaunchPending
                && reopenController.panelContentSince != nil,
            "a reopen inside the launch throttle arms recovery instead of leaving an open empty dock"
        )
        check(
            near(reopenFixture.tilingArea(for: monitor).width, reserved),
            "the reopened dock keeps its strip reserved while its launch is in flight"
        )

        let died = vivaldi(WindowId(40))
        reopenFixture.register(died)
        check(reopenController.adoptPanel(died), "fixture docks a window into the reopened dock")
        reopenController.panelWindowDestroyed(WindowId(40))
        reopenController.setPanel(.off)
        reopenController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        reopenController.setPanel(.on)
        check(
            reopenController.panelSelectedWindow() == nil && reopenController.panelLaunchPending
                && reopenController.panelContentSince != nil,
            "a reopen after the launch's window died issues a new launch and keeps the give-up clock"
        )

        let refillFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let refillController = refillFixture.panel()
        refillFixture.register(vivaldi(WindowId(50)))
        check(refillController.setPanel(.on), "fixture docks and opens the dock")
        refillController.panelWindowDestroyed(WindowId(50))
        refillController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        refillController.panelRefillDueNow()
        check(
            refillController.panelLaunchPending && refillController.panelContentSince != nil,
            "a refill inside the launch throttle starts a launch and keeps the give-up clock"
        )
        check(
            near(refillFixture.tilingArea(for: monitor).width, reserved),
            "the vacant dock keeps its strip reserved while the refill waits for its window"
        )

        let replacement = vivaldi(WindowId(51))
        refillFixture.register(replacement)
        check(refillController.adoptPanel(replacement), "the refill's window docks into the vacant shown slot")
        check(
            refillController.panelContentSince == nil && !refillController.panelLaunchPending
                && refillController.panelSelectedWindow() == WindowId(51),
            "adoption resolves the recovery"
        )
        let written = refillFixture.lastAppliedFrame(of: WindowId(51))
        let dockFrame = refillController.panelFrame(for: monitor)
        check(
            written != nil && near(written!.x, dockFrame.x) && near(written!.width, dockFrame.width)
                && near(written!.height, dockFrame.height),
            "the refilled window is written to the dock strip"
        )
    }

    mutating func panelLaunchThatCannotRefillGivesUp() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fullWidth: Double = 1000 - 16
        let reserved: Double = fullWidth - 300 - 8

        let openedFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let openedController = openedFixture.panel()
        openedController.setPanel(.on)
        check(
            openedController.panel?.open != true,
            "a slot whose launch cannot refill closes the dock in the same pass"
        )
        check(
            openedController.panelContentSince == nil && !openedController.panelLaunchPending,
            "the early give-up clears the recovery and the launch wait"
        )
        check(
            near(openedFixture.tilingArea(for: monitor).width, fullWidth),
            "the early give-up releases the strip without waiting for the timeout"
        )
        openedController.panelRecoverySweep(now: CFAbsoluteTimeGetCurrent() + 2)
        check(
            openedController.panel?.open != true && near(openedFixture.tilingArea(for: monitor).width, fullWidth),
            "one reconcile tick later the strip is still released"
        )

        let refilledFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let refilledController = refilledFixture.panel()
        let element = AXUIElementCreateSystemWide()
        refilledFixture.register(
            WindowRecord(
                windowID: WindowId(30),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        )
        check(refilledController.setPanel(.on), "fixture docks and opens the dock")
        refilledController.panelWindowDestroyed(WindowId(30))
        check(
            refilledController.panel?.open == true && refilledController.panelContentSince != nil,
            "fixture: the shown window died into recovery with a refill scheduled"
        )
        refilledController.panelRefillDueNow()
        check(
            refilledController.panel?.open != true && refilledController.panelContentSince == nil
                && near(refilledFixture.tilingArea(for: monitor).width, fullWidth),
            "a refill whose launch cannot run gives up instead of holding the strip"
        )

        var pendingConfig = config
        pendingConfig.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let pendingFixture = RegionKernelFixture(monitors: [monitor], config: pendingConfig)
        let pendingController = pendingFixture.panel()
        pendingController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(pendingController.setPanel(.on), "fixture opens the dock on a slot whose launch is in flight")
        check(
            pendingController.panel?.open == true && pendingController.panelLaunchPending,
            "a pending launch keeps the dock open while its window starts"
        )
        check(
            near(pendingFixture.tilingArea(for: monitor).width, reserved),
            "a pending launch keeps the strip reserved"
        )
        let since = pendingController.panelContentSince ?? 0
        pendingController.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout - 0.1)
        check(
            pendingController.panel?.open == true && pendingController.panelLaunchPending,
            "a pending launch is not given up before the recovery timeout"
        )
        pendingController.panelRecoverySweep(now: since + PanelController.panelRecoveryTimeout)
        check(
            pendingController.panel?.open != true && !pendingController.panelLaunchPending,
            "the timeout still closes a pending launch that never lands"
        )
    }

    mutating func panelCloseBudgetStopsTheRelaunchLoop() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let element = AXUIElementCreateSystemWide()
        func vivaldi(_ id: Int) -> WindowRecord {
            WindowRecord(
                windowID: WindowId(id),
                pid: 111,
                element: element,
                appElement: element,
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
        check(
            PanelController.panelCloseBudget == budget && PanelController.panelCloseSettle == 30,
            "the close budget is three closes and the settle window is 30 s"
        )

        var now: CFAbsoluteTime = 1000
        let loopFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let loopController = loopFixture.panel()
        let loopLaunches = PanelLaunchCounter()
        loopController.panelAppIsRunning = { _ in true }
        loopController.panelLaunch = { _, _ in loopLaunches.count += 1 }
        check(loopController.setPanel(.on), "fixture opens a vacant dock on a launchable slot")
        check(loopLaunches.count == 1, "the vacant dock's open launches once")
        for close in 1...budget {
            check(dock(loopFixture, loopController, 100 + close), "fixture docks the window for close \(close) of \(budget)")
            now += refill
            loopController.panelWindowDestroyed(WindowId(100 + close))
            if close < budget {
                check(
                    loopController.panel?.open == true && loopController.panelContentSince != nil,
                    "close \(close) of \(budget) keeps the dock open with recovery in flight"
                )
                loopController.panelRefillDueNow()
                check(
                    loopLaunches.count == close + 1,
                    "close \(close) of \(budget) relaunches (\(loopLaunches.count) launches)"
                )
            }
        }
        check(loopController.panel?.open != true, "close \(budget) closes the dock instead of relaunching")
        check(
            loopController.panelContentSince == nil && loopController.panelLaunchPending == false,
            "the tripped dock arms no recovery and no launch"
        )
        check(loopController.panelSelectedWindow() == nil, "the tripped dock keeps its slot vacant")
        check(
            near(loopFixture.tilingArea(for: monitor).width, 1000 - 16),
            "the tripped dock releases the tiling area back to full width"
        )
        check(
            loopLaunches.count == budget,
            "one open plus \(budget - 1) relaunches happen before the trip (\(loopLaunches.count) launches)"
        )
        let launchesAtTrip = loopLaunches.count
        loopController.panelRefillDueNow()
        check(
            loopLaunches.count == launchesAtTrip && loopController.panel?.open != true,
            "a refill tick after the trip launches nothing"
        )
        loopController.panelRecoverySweep(now: now + PanelController.panelRecoveryTimeout)
        check(
            loopLaunches.count == launchesAtTrip && loopController.panel?.open != true,
            "the give-up sweep after the trip launches nothing"
        )

        let beforeReopen = loopLaunches.count
        check(loopController.setPanel(.on), "panel on after a trip reopens the dock")
        check(
            loopController.panel?.open == true && loopLaunches.count == beforeReopen + 1,
            "the reopen launches exactly once (\(loopLaunches.count - beforeReopen) launches)"
        )
        check(dock(loopFixture, loopController, 200), "the reopened dock's window docks")
        now += refill
        loopController.panelWindowDestroyed(WindowId(200))
        check(
            loopController.panel?.open == true && loopController.panelContentSince != nil,
            "one close after a deliberate reopen keeps the dock"
        )
        loopController.panelRefillDueNow()
        check(
            loopLaunches.count == beforeReopen + 2,
            "one close after a deliberate reopen relaunches (\(loopLaunches.count - beforeReopen) launches)"
        )

        var settled: CFAbsoluteTime = 2000
        let spacedFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { settled })
        let spacedController = spacedFixture.panel()
        let spacedLaunches = PanelLaunchCounter()
        spacedController.panelAppIsRunning = { _ in true }
        spacedController.panelLaunch = { _, _ in spacedLaunches.count += 1 }
        check(spacedController.setPanel(.on), "fixture opens the dock for the spaced closes")
        for close in 1...budget {
            check(dock(spacedFixture, spacedController, 300 + close), "fixture docks the spaced window for close \(close)")
            settled += PanelController.panelCloseSettle
            spacedController.panelWindowDestroyed(WindowId(300 + close))
            check(spacedController.panel?.open == true, "a close after the settle interval keeps the dock open")
            spacedController.panelRefillDueNow()
            check(
                spacedLaunches.count == close + 1,
                "a close after the settle interval relaunches (\(spacedLaunches.count) launches)"
            )
        }

        var single: CFAbsoluteTime = 3000
        let onceFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { single })
        let onceController = onceFixture.panel()
        let onceLaunches = PanelLaunchCounter()
        var appRunning = true
        onceController.panelAppIsRunning = { _ in appRunning }
        onceController.panelLaunch = { _, _ in onceLaunches.count += 1 }
        check(onceController.setPanel(.on), "fixture opens the dock for the single close")
        check(dock(onceFixture, onceController, 400), "fixture docks the single-close window")
        single += refill
        onceController.panelWindowDestroyed(WindowId(400))
        check(
            onceController.panel?.open == true && onceController.panelContentSince != nil,
            "a single close keeps today's recovery"
        )
        onceController.panelRefillDueNow()
        check(onceLaunches.count == 2, "a single close still relaunches as today (\(onceLaunches.count) launches)")
        check(dock(onceFixture, onceController, 401), "the relaunched window docks")
        single += refill
        onceController.panelWindowDestroyed(WindowId(401))
        onceController.panelRefillDueNow()
        check(onceLaunches.count == 3, "the second close relaunches (\(onceLaunches.count) launches)")
        check(dock(onceFixture, onceController, 402), "the third window docks")
        appRunning = false
        single += PanelController.panelRefillDelay(appRunning: false)
        onceController.panelWindowDestroyed(WindowId(402))
        check(
            onceController.panel?.open == true && onceController.panelContentSince != nil,
            "an app relaunch keeps the dock recovery"
        )
        onceController.panelRefillDueNow()
        check(onceLaunches.count == 4, "an app relaunch relaunches (\(onceLaunches.count) launches)")
        appRunning = true
        check(dock(onceFixture, onceController, 403), "the app's restored window docks")
        single += refill
        onceController.panelWindowDestroyed(WindowId(403))
        check(
            onceController.panel?.open == true && onceController.panelContentSince != nil,
            "the first close after an app relaunch keeps the dock"
        )
        onceController.panelRefillDueNow()
        check(
            onceLaunches.count == 5,
            "the app relaunch reset the budget, so one more close relaunches (\(onceLaunches.count) launches)"
        )

        var shortNow: CFAbsoluteTime = 4000
        let shortFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { shortNow })
        let shortController = shortFixture.panel()
        let shortLaunches = PanelLaunchCounter()
        shortController.panelAppIsRunning = { _ in true }
        shortController.panelLaunch = { _, _ in shortLaunches.count += 1 }
        check(shortController.setPanel(.on), "fixture opens the dock for the short-lived windows")
        for close in 1...budget {
            check(dockBudgetWindow(shortFixture, shortController, 900 + close), "fixture docks short-lived window \(close)")
            shortNow += 10
            shortController.panelWindowDestroyed(WindowId(900 + close))
            if close < budget {
                check(
                    shortController.panel?.open == true && shortController.panelContentSince != nil,
                    "short-lived close \(close) keeps the dock open"
                )
                shortController.panelRefillDueNow()
                check(
                    shortLaunches.count == close + 1,
                    "short-lived close \(close) relaunches (\(shortLaunches.count) launches)"
                )
            }
        }
        check(
            shortController.panel?.open != true,
            "three closes of windows that lived 10 s each trip the budget"
        )
        let shortLaunchesAtTrip = shortLaunches.count
        shortController.panelRefillDueNow()
        shortController.panelRecoverySweep(now: shortNow + PanelController.panelRecoveryTimeout)
        check(
            shortLaunches.count == shortLaunchesAtTrip && shortController.panel?.open != true,
            "no relaunch after the short-lived closes trip the budget"
        )
    }

    mutating func panelCloseBudgetIgnoresExpectedLossesAndQuits() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)

        var now: CFAbsoluteTime = 1000
        let expectedFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let expectedController = expectedFixture.panel()
        let expectedLaunches = PanelLaunchCounter()
        expectedController.panelAppIsRunning = { _ in true }
        expectedController.panelLaunch = { _, _ in expectedLaunches.count += 1 }
        check(expectedController.setPanel(.on), "fixture opens the dock for the expected losses")
        for loss in 1...3 {
            check(dockBudgetWindow(expectedFixture, expectedController, 500 + loss), "fixture docks the window for expected loss \(loss)")
            now += refill
            expectedController.panelLoss[WindowId(500 + loss)] = .expected
            expectedController.panelWindowDestroyed(WindowId(500 + loss))
            check(
                expectedController.panelLoss[WindowId(500 + loss)] == nil,
                "expected loss \(loss) consumes the mark"
            )
            check(
                expectedController.panel?.open == true && expectedController.panelContentSince != nil,
                "expected loss \(loss) keeps the dock open with recovery in flight"
            )
            expectedController.panelRefillDueNow()
            check(
                expectedLaunches.count == loss + 1,
                "expected loss \(loss) relaunches (\(expectedLaunches.count) launches)"
            )
        }
        check(
            expectedController.panel?.open == true && expectedLaunches.count == 4,
            "three expected losses never trip the close budget"
        )

        var quitNow: CFAbsoluteTime = 2000
        let quitFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { quitNow })
        let quitController = quitFixture.panel()
        let quitLaunches = PanelLaunchCounter()
        var appRunning = true
        quitController.panelAppIsRunning = { _ in appRunning }
        quitController.panelLaunch = { _, _ in quitLaunches.count += 1 }
        check(quitController.setPanel(.on), "fixture opens the dock for the quit cycles")
        for cycle in 1...3 {
            check(dockBudgetWindow(quitFixture, quitController, 600 + cycle), "fixture docks the window for quit cycle \(cycle)")
            quitNow += refill
            appRunning = true
            quitController.panelWindowDestroyed(WindowId(600 + cycle))
            appRunning = false
            check(quitController.panel?.open == true, "quit cycle \(cycle) keeps the dock open")
            quitController.panelRefillDueNow()
            check(
                quitLaunches.count == cycle + 1,
                "quit cycle \(cycle) relaunches (\(quitLaunches.count) launches)"
            )
            appRunning = true
        }
        check(
            quitController.panel?.open == true && quitLaunches.count == 4,
            "three quit cycles reopen the dock every time"
        )
    }

    mutating func panelCloseBudgetResetsOnEveryOpen() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)

        var now: CFAbsoluteTime = 1000
        let reopenFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let reopenController = reopenFixture.panel()
        let reopenLaunches = PanelLaunchCounter()
        reopenController.panelAppIsRunning = { _ in true }
        reopenController.panelLaunch = { _, _ in reopenLaunches.count += 1 }
        check(reopenController.setPanel(.on), "fixture opens the dock for the panel on reset")
        for close in 1...2 {
            check(dockBudgetWindow(reopenFixture, reopenController, 700 + close), "fixture docks window \(close) for the panel on reset")
            now += refill
            reopenController.panelWindowDestroyed(WindowId(700 + close))
            check(reopenController.panel?.open == true, "close \(close) keeps the dock open")
            reopenController.panelRefillDueNow()
            check(reopenLaunches.count == close + 1, "close \(close) relaunches (\(reopenLaunches.count) launches)")
        }
        check(dockBudgetWindow(reopenFixture, reopenController, 703), "the third window docks before panel on")
        let beforeOn = reopenLaunches.count
        check(reopenController.setPanel(.on), "panel on while open is accepted")
        check(reopenController.panel?.open == true, "panel on while open keeps the dock open")
        now += refill
        reopenController.panelWindowDestroyed(WindowId(703))
        check(
            reopenController.panel?.open == true && reopenController.panelContentSince != nil,
            "one close after panel on while open keeps the dock"
        )
        reopenController.panelRefillDueNow()
        check(
            reopenLaunches.count == beforeOn + 1,
            "panel on while open reset the budget, so the close relaunches (\(reopenLaunches.count) launches)"
        )

        var tripNow: CFAbsoluteTime = 2000
        let adoptedFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { tripNow })
        let adoptedController = adoptedFixture.panel()
        let adoptedLaunches = PanelLaunchCounter()
        adoptedController.panelAppIsRunning = { _ in true }
        adoptedController.panelLaunch = { _, _ in adoptedLaunches.count += 1 }
        check(adoptedController.setPanel(.on), "fixture opens the dock for the adoption reopen")
        for close in 1...3 {
            check(dockBudgetWindow(adoptedFixture, adoptedController, 800 + close), "fixture docks window \(close) for the adoption trip")
            tripNow += refill
            adoptedController.panelWindowDestroyed(WindowId(800 + close))
            if close < 3 {
                adoptedController.panelRefillDueNow()
            }
        }
        check(adoptedController.panel?.open != true, "three closes trip the dock before the adoption")
        check(dockBudgetWindow(adoptedFixture, adoptedController, 803), "an at-dock window is adopted after the trip")
        check(adoptedController.panel?.open == true, "the adoption reopens the dock")
        let beforeClose = adoptedLaunches.count
        tripNow += refill
        adoptedController.panelWindowDestroyed(WindowId(803))
        check(
            adoptedController.panel?.open == true && adoptedController.panelContentSince != nil,
            "one close after the adoption reopen keeps the dock"
        )
        adoptedController.panelRefillDueNow()
        check(
            adoptedLaunches.count == beforeClose + 1,
            "the adoption reopen reset the budget, so one close relaunches (\(adoptedLaunches.count) launches)"
        )
    }

    mutating func panelCloseBudgetIgnoresConfirmedEngineLosses() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)

        var rebuildNow: CFAbsoluteTime = 1000
        let rebuildFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { rebuildNow })
        let rebuildController = rebuildFixture.panel()
        let rebuildLaunches = PanelLaunchCounter()
        rebuildController.panelAppIsRunning = { _ in true }
        rebuildController.panelLaunch = { _, _ in rebuildLaunches.count += 1 }
        check(rebuildController.setPanel(.on), "fixture opens the dock for the engine losses")
        for loss in 1...3 {
            check(dockBudgetWindow(rebuildFixture, rebuildController, 500 + loss), "fixture docks window \(loss) for the engine loss")
            rebuildNow += refill
            _ = rebuildFixture.updateDisplayContexts(to: [monitor])
            rebuildController.sweepDeadPanelWindows(alive: [:])
            check(
                rebuildController.panel?.open == true && (rebuildController.panelCloseStreak[0]?.closes ?? 0) == 0,
                "engine loss \(loss) keeps the dock open with no close counted"
            )
            rebuildController.panelLastLaunchAt[0] = nil
            rebuildController.panelRefillDueNow()
            check(
                rebuildLaunches.count == loss + 1,
                "engine loss \(loss) relaunches (\(rebuildLaunches.count) launches)"
            )
            rebuildController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        }
        check(
            rebuildController.panel?.open == true && rebuildLaunches.count == 4,
            "three engine losses never trip the close budget"
        )

        var userNow: CFAbsoluteTime = 2000
        let userFixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { userNow })
        let userController = userFixture.panel()
        let userLaunches = PanelLaunchCounter()
        userController.panelAppIsRunning = { _ in true }
        userController.panelLaunch = { _, _ in userLaunches.count += 1 }
        check(userController.setPanel(.on), "fixture opens the dock for the user close after a loss")
        check(dockBudgetWindow(userFixture, userController, 600), "fixture docks the window for the user close")
        userNow += refill
        _ = userFixture.updateDisplayContexts(to: [monitor])
        userController.sweepDeadPanelWindows(alive: [:])
        check(
            userController.panel?.open == true && (userController.panelCloseStreak[0]?.closes ?? 0) == 0,
            "one engine loss counts no close before the user close"
        )
        userController.panelLastLaunchAt[0] = nil
        userController.panelRefillDueNow()
        check(dockBudgetWindow(userFixture, userController, 601), "the replacement window docks after the engine loss")
        userNow += refill
        userController.panelWindowDestroyed(WindowId(601))
        check(
            userController.panel?.open == true && (userController.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user destroy after an engine loss counts as the first close"
        )
        userController.panelRefillDueNow()
        check(userLaunches.count == 3, "the first user close relaunches (\(userLaunches.count) launches)")
    }

    mutating func panelCloseBudgetResetsOnASpaceRestore() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the Space restore")
        for close in 1...3 {
            check(dockBudgetWindow(fixture, controller, 700 + close), "fixture docks window \(close) before the Space restore")
            now += refill
            controller.panelWindowDestroyed(WindowId(700 + close))
            if close < 3 {
                controller.panelRefillDueNow()
            }
        }
        check(controller.panel?.open != true, "three closes trip the dock before the Space restore")

        let restored = WindowId(704)
        fixture.register(budgetWindow(704))
        fixture.restoreContext(on: monitor, region: PanelController.contextState(
            panel: Engine.PanelState(windows: [0: restored], selected: 0, open: true), width: nil, maximized: false), focusing: nil)
        check(
            controller.panel?.open == true && controller.panel?.windows[0] == restored,
            "the Space restore opens the dock with its window"
        )
        now += refill
        controller.panelWindowDestroyed(restored)
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "one close after the Space restore keeps the dock open at close 1"
        )
        controller.panelRefillDueNow()
        check(launches.count == 4, "the first close after the Space restore relaunches (\(launches.count) launches)")

        check(dockBudgetWindow(fixture, controller, 705), "the second window docks after the Space restore")
        now += refill
        controller.panelWindowDestroyed(WindowId(705))
        check(controller.panel?.open == true, "the second close after the Space restore keeps the dock open")
        controller.panelRefillDueNow()
        check(dockBudgetWindow(fixture, controller, 706), "the third window docks after the Space restore")
        now += refill
        controller.panelWindowDestroyed(WindowId(706))
        check(controller.panel?.open != true, "three closes after the Space restore trip the dock")
    }

    mutating func panelCloseBudgetDropsAMarkWhenTheSlotTakesTheRecordAgain() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the surviving record")
        let id = WindowId(900)
        check(dockBudgetWindow(fixture, controller, 900), "the dock keeps the window the rebuild will mark")
        _ = fixture.updateDisplayContexts(to: [monitor])
        check(controller.panelLoss[id] != nil, "the rebuild marks the surviving window")
        controller.panel?.windows[0] = nil
        check(dockBudgetWindow(fixture, controller, 900), "the surviving window's slot takes its record again")
        now += refill
        controller.panelWindowDestroyed(id)
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user close after the record is taken again counts 1"
        )
    }

    mutating func panelCloseBudgetDropsAMarkWhenTheSweepSeesTheWindowAlive() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the sweep liveness")
        let id = WindowId(910)
        check(dockBudgetWindow(fixture, controller, 910), "the dock keeps the window the sweep will find alive")
        _ = fixture.updateDisplayContexts(to: [monitor])
        check(controller.panelLoss[id] != nil, "the rebuild marks the window before the sweep")
        let living: [WindowId: Box] = [id: Box(x: 660, y: 8, width: 332, height: 784)]
        controller.sweepDeadPanelWindows(alive: living)
        check(controller.panelLoss[id] != nil, "the first living sighting keeps the mark")
        controller.sweepDeadPanelWindows(alive: living)
        check(controller.panelLoss[id] == nil, "the second living sighting drops the mark")
        now += refill
        controller.panelWindowDestroyed(id)
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user close after the sweep liveness counts 1"
        )
    }

    mutating func panelCloseBudgetWaitsForASecondSweepSighting() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the animation race")
        let id = WindowId(930)
        check(dockBudgetWindow(fixture, controller, 930), "the dock keeps the window the sweep will list once")
        _ = fixture.updateDisplayContexts(to: [monitor])
        check(controller.panelLoss[id] != nil, "the rebuild marks the window before the race")
        controller.sweepDeadPanelWindows(alive: [id: Box(x: 660, y: 8, width: 332, height: 784)])
        check(controller.panelLoss[id] != nil, "one living sighting keeps the mark")
        controller.sweepDeadPanelWindows(alive: [:])
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
            "the confirmation after one living sighting is not a user close"
        )
    }

    mutating func panelCloseBudgetSpaceRestoreDropsAMark() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the Space restore")
        let id = WindowId(940)
        check(dockBudgetWindow(fixture, controller, 940), "the dock keeps the window the rebuild will mark")
        _ = fixture.updateDisplayContexts(to: [monitor])
        check(controller.panelLoss[id] != nil, "the rebuild marks the window before the restore")
        controller.panel?.windows[0] = nil
        fixture.register(budgetWindow(940))
        fixture.restoreContext(on: monitor, region: PanelController.contextState(
            panel: Engine.PanelState(windows: [0: id], selected: 0, open: true), width: nil, maximized: false), focusing: nil)
        check(
            controller.panel?.windows[0] == id,
            "the Space restore reinstates the recycled id"
        )
        now += refill
        controller.panelWindowDestroyed(id)
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a close of the restored window counts 1"
        )
    }

    mutating func panelCloseBudgetResetsWhenTheAppQuitsBeforeTheDestroy() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock before the quit")
        for close in 1...2 {
            check(dockBudgetWindow(fixture, controller, 500 + close), "the dock takes window \(close) before the quit")
            now += refill
            controller.panelWindowDestroyed(WindowId(500 + close))
            check(
                controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == close,
                "close \(close) before the quit counts"
            )
            controller.panelRefillDueNow()
        }
        check(dockBudgetWindow(fixture, controller, 503), "the dock takes the window the quit catches")
        controller.panelAppIsRunning = { _ in false }
        now += refill
        controller.panelWindowDestroyed(WindowId(503))
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
            "a quit before the destroy starts a fresh budget"
        )
        controller.panelAppIsRunning = { _ in true }
        controller.panelLastLaunchAt[0] = nil
        controller.panelRefillDueNow()
        check(dockBudgetWindow(fixture, controller, 504), "the replacement window docks after the quit")
        now += refill
        controller.panelWindowDestroyed(WindowId(504))
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "the next user close after the quit counts 1"
        )
    }

    mutating func panelCloseBudgetClearsMarksWhenTheDockTrips() {
        let monitor = budgetMonitor()
        var config = budgetConfig()
        config.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        )
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the two-slot dock for the trip")
        check(dockBudgetWindow(fixture, controller, 800), "the first slot takes a window before the trip")
        check(dockBudgetWindow(fixture, controller, 801), "the second slot keeps a survivor across the trip")
        _ = fixture.updateDisplayContexts(to: [monitor])
        check(
            controller.panelLoss[WindowId(800)] != nil
                && controller.panelLoss[WindowId(801)] != nil,
            "the rebuild marks both dock windows"
        )
        now += refill
        controller.panelWindowDestroyed(WindowId(800))
        controller.panelRefillDueNow()
        for close in 1...3 {
            check(dockBudgetWindow(fixture, controller, 801 + close), "the trip's close \(close) docks a window")
            now += refill
            controller.panelWindowDestroyed(WindowId(801 + close))
            if close < 3 { controller.panelRefillDueNow() }
        }
        check(controller.panel?.open != true, "three closes trip the dock")
        check(controller.panel?.windows[1] == WindowId(801), "the survivor stays in the second slot")
        controller.cyclePanel(1)
        check(controller.setPanel(.on), "the second slot reopens the dock")
        now += refill
        controller.panelWindowDestroyed(WindowId(801))
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[1]?.closes ?? 0) == 1,
            "the survivor's first close after the trip counts 1"
        )
    }

    mutating func panelCloseBudgetSweepClearsWhenTheAppIsGone() {
        let monitor = budgetMonitor()
        let config = budgetConfig()
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the dock for the sweep-only reset")
        check(dockBudgetWindow(fixture, controller, 950), "the first window docks before the quit")
        now += refill
        controller.panelWindowDestroyed(WindowId(950))
        controller.panelRefillDueNow()
        check(dockBudgetWindow(fixture, controller, 951), "the second window docks before the monitor goes away")
        fixture.replaceMonitorsPreservingContexts([])
        now += refill
        controller.panelWindowDestroyed(WindowId(951))
        check(
            (controller.panelCloseStreak[0]?.closes ?? 0) == 2,
            "the destroy without a monitor counts the second close"
        )
        controller.panelAppIsRunning = { _ in false }
        now += PanelController.panelRecoveryTimeout
        controller.panelRecoverySweep(now: now)
        check(
            (controller.panelCloseStreak[0]?.closes ?? 0) == 0,
            "the sweep clears the streak when the app is gone"
        )
    }

    mutating func panelCloseBudgetResetsOnASlotSwitch() {
        let monitor = budgetMonitor()
        var config = budgetConfig()
        config.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        )
        let refill = PanelController.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let fixture = RegionKernelFixture(monitors: [monitor], config: config, clock: { now })
        let controller = fixture.panel()
        let launches = PanelLaunchCounter()
        controller.panelAppIsRunning = { _ in true }
        controller.panelLaunch = { _, _ in launches.count += 1 }
        check(controller.setPanel(.on), "fixture opens the two-slot dock for the cycle")
        check(dockBudgetWindow(fixture, controller, 700), "the first slot takes a window before the cycle")
        check(dockBudgetWindow(fixture, controller, 701), "the second slot takes a window before the cycle")
        now += refill
        controller.panelWindowDestroyed(WindowId(700))
        controller.panelRefillDueNow()
        check(dockBudgetWindow(fixture, controller, 702), "the first close docks a replacement")
        now += refill
        controller.panelWindowDestroyed(WindowId(702))
        controller.panelRefillDueNow()
        check(dockBudgetWindow(fixture, controller, 703), "the second close docks a replacement")
        check(
            (controller.panelCloseStreak[0]?.closes ?? 0) == 2,
            "two closes accumulate before the cycle"
        )
        controller.cyclePanel(1)
        controller.cyclePanel(1)
        check(controller.panel?.selected == 0, "two cycle steps return to the first slot")
        now += refill
        controller.panelWindowDestroyed(WindowId(703))
        check(
            controller.panel?.open == true && (controller.panelCloseStreak[0]?.closes ?? 0) == 1,
            "the slot switch resets the budget"
        )
    }

    mutating func panelAdoptionAndToggle() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let docked = WindowRecord(
            windowID: WindowId(10),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
        let parked = WindowRecord(
            windowID: WindowId(11),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 999, y: 799, width: 300, height: 784)
        )
        fixture.register(docked)
        fixture.register(parked)

        check(controller.setPanel(.on), "setPanel(on) adopts and opens the dock")
        check(
            controller.panelSelectedWindow() == WindowId(11) && controller.panel?.open == true,
            "setPanel(on) docks the parked candidate OPEN"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "setPanel(on) reserves the dock strip"
        )
        let dockFrame = fixture.lastAppliedFrame(of: WindowId(11))
        let expected = controller.panelFrame(for: monitor)
        check(
            dockFrame != nil && near(dockFrame!.x, expected.x) && near(dockFrame!.width, expected.width),
            "setPanel(on) writes the dock frame"
        )

        check(controller.setPanel(.off), "setPanel(off) closes the dock")
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16),
            "setPanel(off) releases the reservation"
        )

        let disabled = Config()
        let disabledEngineFixture = RegionKernelFixture(monitors: [monitor], config: disabled)
        let disabledEngineController = disabledEngineFixture.panel()
        check(!disabledEngineController.panelEnabled, "empty panel config disables the dock")
        check(!disabledEngineController.setPanel(.toggle), "setPanel on a disabled dock fails")
        check(!disabledEngineController.adoptPanelWindowsIfVacant(), "disabled dock adopts nothing")
    }

    mutating func panelBackgroundClaimRules() {
        let dock = Box(x: 700, y: 8, width: 292, height: 784)
        check(
            PanelController.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 784), dock: dock),
            "dock frame: an exact match sits at the dock"
        )
        check(
            PanelController.frameSitsAtDock(frame: Box(x: 600, y: 8, width: 392, height: 784), dock: dock),
            "dock frame: a different width still sits at the dock (right-anchored)"
        )
        check(
            !PanelController.frameSitsAtDock(frame: Box(x: 100, y: 8, width: 292, height: 784), dock: dock),
            "dock frame: a mid-screen window does not"
        )
        check(
            !PanelController.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 200), dock: dock),
            "dock frame: a short strip over the dock is not dock content"
        )

        check(
            PanelController.panelBackgroundClaim(parked: true, atDock: false, titleMarked: false, launchPending: false),
            "claim: parked windows (the hidden dock) are dock content"
        )
        check(
            PanelController.panelBackgroundClaim(parked: false, atDock: true, titleMarked: false, launchPending: false),
            "claim: a window at the dock frame re-opens the dock"
        )
        check(
            PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: true, launchPending: false),
            "claim: title-marked windows are dock content by definition"
        )
        check(
            PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: true),
            "claim: the panel's own pending launch may dock"
        )
        check(
            !PanelController.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: false),
            "claim: a fresh on-screen window of an unfiltered app is the user's"
        )

        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        fixture.register(
            WindowRecord(
                windowID: WindowId(7),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 100, y: 200, width: 332, height: 400)
            )
        )
        check(
            !controller.adoptPanelWindowsIfVacant(),
            "background sweep does not claim a mid-screen window of the app"
        )
        check(controller.panel == nil, "no dock was built from the user's window")
        check(
            controller.adoptPanelWindowsIfVacant(explicit: true),
            "the explicit panel-on flow may still adopt it"
        )
        check(controller.panelSelectedWindow() == WindowId(7), "explicit adoption docks the window")
    }

    mutating func panelNeverStealsAssignedWindow() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        for (id, owner) in [(WindowId(1), "kitty"), (WindowId(2), "Vivaldi")] {
            fixture.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: owner,
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: fixture.modelPolicy())
        Model.insert(&workspace.state, WindowId(2), nil, policy: fixture.modelPolicy())
        check(workspace.state.columns.count == 2, "fixture starts with two tiled columns")

        check(!controller.adoptPanelWindowsIfVacant(), "an all-assigned matching app adopts nothing")
        check(controller.panel == nil, "no dock without an unassigned candidate")
        check(
            workspace.state.columns.flatMap { $0 }.contains(WindowId(2)),
            "the assigned Vivaldi window keeps its column"
        )
        check(controller.panelSelectedWindow() == nil, "no window is docked while only assigned candidates exist")

        fixture.register(
            WindowRecord(
                windowID: WindowId(3),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        )
        check(controller.adoptPanelWindowsIfVacant(), "the dedicated unassigned window docks")
        check(controller.panelSelectedWindow() == WindowId(3), "the dedicated window is the dock")
        check(
            workspace.state.columns.flatMap { $0 } == [WindowId(1), WindowId(2)],
            "the tiling is untouched by the dedicated dock"
        )
    }

    mutating func panelAdoptionDoorsLeaveForeignWindowsAlone() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let element = AXUIElementCreateSystemWide()
        func window(_ id: WindowId, owner: String, frame: Box) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
                ownerName: owner,
                title: "",
                classification: .tiled,
                frame: frame
            )
        }

        let recoveryFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let recoveryController = recoveryFixture.panel()
        let docked = window(WindowId(10), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
        recoveryFixture.register(docked)
        recoveryController.panel = Engine.PanelState(windows: [0: docked.windowID], selected: 0, open: true)
        recoveryController.panelWindowDestroyed(docked.windowID)
        check(
            recoveryController.panel?.open == true && recoveryController.panelContentSince != nil,
            "fixture: the shown dock window died into recovery"
        )
        let overlayOwned = window(WindowId(11), owner: "Vivaldi", frame: Box(x: 340, y: 300, width: 320, height: 200))
        recoveryFixture.register(overlayOwned)
        recoveryFixture.claimFloatingWindow(overlayOwned.windowID, owner: "overlay")
        check(
            overlayOwned.isTiled,
            "fixture: the pinned claim still reads tiling-tiled until the overlay floats it"
        )
        recoveryController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        recoveryController.panelRefillDueNow()
        check(recoveryController.panelLaunchPending, "fixture: the recovery refill is waiting on a launch")
        check(
            !recoveryController.adoptPanelWindowsIfVacant(),
            "panel recovery does not dock the window the caps overlay pinned"
        )
        check(
            recoveryController.panelSelectedWindow() == nil && recoveryController.panel?.windows[0] == nil,
            "the recovered slot stays vacant for its launch"
        )
        check(
            recoveryController.panelContentSince != nil,
            "the vacant shown slot keeps its recovery and the give-up deadline"
        )
        recoveryFixture.detachOwnedWindow(overlayOwned)
        check(
            overlayOwned.tilingMode == .userFloating && !recoveryController.isPanelWindow(overlayOwned.windowID),
            "the caps summon owns the window, the dock never does"
        )

        var twoSlots = config
        twoSlots.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "net.kovidgoyal.kitty", ownerName: "kitty", titleContains: "", launchArgument: ""
            )
        )
        let switcherFixture = RegionKernelFixture(monitors: [monitor], config: twoSlots)
        let switcherController = switcherFixture.panel()
        let shown = window(WindowId(20), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
        switcherFixture.register(shown)
        switcherController.panel = Engine.PanelState(windows: [0: shown.windowID], selected: 0, open: true)
        let fresh = window(WindowId(21), owner: "kitty", frame: Box(x: 120, y: 140, width: 320, height: 400))
        switcherFixture.register(fresh)
        check(
            switcherController.canAdoptPanel(fresh) && !switcherController.panelClaimEligible(fresh),
            "fixture: the fresh window passes explicit adoption and no background claim"
        )
        switcherController.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
        switcherController.cyclePanel(1)
        check(switcherController.panel?.selected == 1, "the switch still selects the requested slot")
        check(
            switcherController.panel?.windows[1] == nil && !switcherController.isPanelWindow(fresh.windowID),
            "a vacant-slot switch does not dock the user's fresh window"
        )
        check(
            fresh.isTiled && switcherFixture.tiledAssignment(of: fresh.windowID) == nil,
            "the fresh window keeps its tiling disposition and stays unassigned"
        )
        check(
            switcherController.panelContentSince != nil && switcherController.panelLaunchPending,
            "the vacant shown slot starts recovery and its own launch instead"
        )
    }

    mutating func panelUserResizeIsRemembered() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(10),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 750, y: 8, width: 242, height: 784)
        )
        fixture.register(record)
        check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
        check(
            near(controller.panelWidth(for: monitor), 250),
            "default width comes from the fraction before any resize"
        )

        record.frame = Box(x: 592, y: 8, width: 400, height: 784)
        controller.applyPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 400),
            "a user resize becomes the saved dock width"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 400 - 8),
            "the reservation follows the resized width"
        )
        let docked = fixture.lastAppliedFrame(of: WindowId(10))
        check(
            docked != nil && near(docked!.width, 400) && near(docked!.x, 1000 - 8 - 400),
            "the dock re-glues to the right edge at the resized width"
        )

        record.frame = Box(x: 900, y: 8, width: 50, height: 784)
        controller.applyPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 160),
            "a too-narrow resize clamps to the minimum"
        )

        let snapshot = fixture.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 160),
            "the resized width is carried in the snapshot"
        )
        check(StatePersistence.isValid(snapshot), "snapshot with a panel width stays valid")
        let successorFixture = RegionKernelFixture(monitors: [monitor], config: config)
        let successorController = successorFixture.panel()
        _ = successorFixture.restore(from: snapshot)
        check(
            near(successorController.panelWidth(for: monitor), 160),
            "the resized width survives the restore"
        )

        let before = controller.panelWidth(for: monitor)
        record.frame = Box(x: 832, y: 30, width: 160, height: 700)
        controller.applyPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), before),
            "a width-unchanged gesture does not touch the saved width"
        )
        check(
            near(fixture.lastAppliedFrame(of: WindowId(10))?.height ?? 0, 784),
            "a height-only resize rubber-bands back to the dock height"
        )
    }

    mutating func panelSavedWidthFitsTheCurrentWorkArea() {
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
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let element = AXUIElementCreateSystemWide()
        func dockWindow(frame: Box) -> WindowRecord {
            WindowRecord(
                windowID: WindowId(10), pid: 111, element: element, appElement: element,
                ownerName: "Vivaldi", title: "", classification: .tiled, frame: frame
            )
        }

        let fixture = RegionKernelFixture(monitors: [wide], config: config)
        let controller = fixture.panel()
        let record = dockWindow(frame: Box(x: 3440 - 8 - 300, y: 8, width: 300, height: 1424))
        fixture.register(record)
        check(controller.setPanel(.on), "fixture docks on the wide work area")
        record.frame = Box(x: 3440 - 8 - 2064, y: 8, width: 2064, height: 1424)
        controller.applyPanelUserResize(record.windowID)
        check(
            near(controller.panelWidth(for: wide), 2064),
            "the drag band allows a 2064pt dock on the wide work area"
        )
        let snapshot = fixture.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 2064) && StatePersistence.isValid(snapshot),
            "state.json carries the width the user dragged"
        )

        let scaledEngineFixture = RegionKernelFixture(monitors: [scaled], config: config)
        let scaledEngineController = scaledEngineFixture.panel()
        _ = scaledEngineFixture.restore(from: snapshot)
        let restored = dockWindow(frame: Box(x: 0, y: 0, width: 300, height: 300))
        scaledEngineFixture.register(restored)
        check(scaledEngineController.setPanel(.on), "fixture re-opens the dock on the scaled work area")
        check(
            scaledEngineController.panelSelectedWindow() == restored.windowID,
            "fixture: the shown slot holds the restored dock window"
        )

        let workWidth = scaled.workArea.width
        let fitted = PanelController.clampedPanelWidth(2064, workAreaWidth: workWidth)
        let dock = scaledEngineFixture.lastAppliedFrame(of: restored.windowID)
        let area = scaledEngineFixture.tilingArea(for: scaled)
        check(dock != nil && near(dock!.width, fitted), "the saved width is clamped to the current work area")
        check(
            dock != nil && near(dock!.x + dock!.width, workWidth - 8),
            "the dock re-glues to the work area's inset right edge"
        )
        check(
            near(area.width, workWidth - 16 - fitted - 8),
            "the reservation fits the current work area"
        )
        check(
            dock != nil && dock!.x >= area.x + area.width - 0.5,
            "the tiling area ends at the dock's left border instead of running under it"
        )

        let wideAgainFixture = RegionKernelFixture(monitors: [wide], config: config)
        let wideAgainController = wideAgainFixture.panel()
        _ = wideAgainFixture.restore(from: snapshot)
        check(
            near(wideAgainController.panelWidth(for: wide), 2064),
            "the dragged width returns on the wide work area"
        )
    }

    mutating func panelConfiguredWidthFitsTheCurrentWorkArea() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1920, height: 1080),
            frame: Box(x: 0, y: 0, width: 1920, height: 1080)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 4096
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(10), pid: 111, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: 1400, y: 8, width: 500, height: 1064)
        )
        fixture.register(record)
        check(controller.setPanel(.on), "fixture docks the configured-width window")

        let workWidth = monitor.workArea.width
        let dock = fixture.lastAppliedFrame(of: record.windowID)
        let area = fixture.tilingArea(for: monitor)
        check(
            dock != nil && near(dock!.width, 1152),
            "a configured 4096pt width lands at 0.6 of a 1920pt work area"
        )
        check(
            dock != nil && near(dock!.x + dock!.width, workWidth - 8),
            "the dock re-glues to the work area's inset right edge"
        )
        check(
            near(area.width, workWidth - 16 - 1152 - 8),
            "the reservation fits inside the work area"
        )
        check(
            dock != nil && dock!.x >= area.x + area.width - 0.5,
            "the tiling area ends at the dock's left border instead of running under it"
        )
    }

    mutating func panelOpenOnSuspendedDisplayDocksOnResume() {
        let monitor = Self.isolatedDisplay(911, x: 200_000)
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(ownerName: "kitty", titleContains: "overflow-panel")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 5
        fixture.spaceOfDisplay = [monitor.id: 5]
        let record = Self.isolatedRecord(52, on: monitor, space: 5)
        record.title = "overflow-panel"
        record.offScreen = false
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: 52], selected: 0, open: false)
        controller.snapPanelBackToDock()
        guard let parked = fixture.lastAppliedFrame(of: 52) else {
            check(false, "fixture parks the docked window")
            return
        }

        fixture.suspendedDisplays = [monitor.id]
        check(
            controller.setPanel(.on) && controller.panel?.open == true,
            "panel on during suspension still changes the dock model"
        )
        check(fixture.lastAppliedFrame(of: 52) == parked, "a suspended open publishes no dock frame")

        fixture.readSpaceSnapshot(showing: 5, on: [monitor.id])
        fixture.sessionSpaceDidChange()
        check(
            !fixture.suspendedDisplays.contains(monitor.id),
            "the confirmed topology lifts the suspension"
        )
        check(
            fixture.lastAppliedFrame(of: 52) == controller.panelShownFrame(for: monitor),
            "the resume path docks the window of a dock opened while suspended"
        )

        fixture.suspendedDisplays = [monitor.id]
        fixture.noteAppliedFrame(parked, of: 52)
        fixture.suspendedDisplays = []
        fixture.relayout(monitor, animated: false)
        check(
            fixture.lastAppliedFrame(of: 52) == controller.panelShownFrame(for: monitor),
            "a monitor publication docks the open panel"
        )
    }

    mutating func panelUserResizePreviewsLive() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(10),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 750, y: 8, width: 242, height: 784)
        )
        fixture.register(record)
        check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
        check(
            near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 250),
            "fixture baseline: the dock write landed at the fraction width"
        )

        fixture.beginResize(WindowId(10))
        record.frame = Box(x: 642, y: 8, width: 350, height: 784)
        controller.previewPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 350),
            "a live tick drives the reservation with the observed width"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 350 - 8),
            "the tiling reflows under the hand in real time"
        )
        check(
            near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 250),
            "the docked window itself is never written during the gesture"
        )

        record.frame = Box(x: 692, y: 8, width: 300, height: 784)
        controller.previewPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 300),
            "each live tick re-derives from the current observed width"
        )

        record.frame = Box(x: 692, y: 30, width: 300, height: 700)
        controller.previewPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 300),
            "a width-unchanged tick keeps the reservation"
        )

        fixture.cancelContext(on: monitor.id)
        record.frame = Box(x: 592, y: 8, width: 400, height: 784)
        controller.applyPanelUserResize(WindowId(10))
        check(
            near(controller.panelWidth(for: monitor), 400),
            "the release saves the final observed width"
        )
        check(
            near(fixture.lastAppliedFrame(of: WindowId(10))?.width ?? 0, 400)
                && near(fixture.lastAppliedFrame(of: WindowId(10))?.x ?? 0, 592),
            "the release re-glues the docked window at the final width"
        )
        let snapshot = fixture.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 400),
            "the final width persists (live ticks never wrote state)"
        )
    }

    mutating func panelBoundarySplitterWorksFromTilingSide() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let tiled = WindowRecord(
            windowID: WindowId(1),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 8, y: 8, width: 726, height: 784)
        )
        let docked = WindowRecord(
            windowID: WindowId(10),
            pid: 222,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 742, y: 8, width: 250, height: 784)
        )
        fixture.register(tiled)
        fixture.register(docked)
        check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: LayoutPolicy(visibleColumns: 2))
        fixture.relayout(monitor, animated: false)
        check(
            near(controller.panelWidth(for: monitor), 250)
                && near(fixture.tilingArea(for: monitor).width, 726),
            "fixture baseline: fraction dock reserves a quarter, one column fills the rest"
        )

        tiled.frame = Box(x: 8, y: 8, width: 776, height: 784)
        fixture.applyUserResize( WindowId(1), live: true)
        check(
            near(controller.panelWidth(for: monitor), 200),
            "live boundary tick: the reservation follows the dragged border (nothing did before)"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 776),
            "the tiling area grows under the hand in real time"
        )
        let dockFrame = fixture.lastAppliedFrame(of: WindowId(10))
        check(
            dockFrame != nil && near(dockFrame!.width, 200) && near(dockFrame!.x, 792),
            "the dock re-glues to the moving boundary live (one splitter from both sides)"
        )

        controller.panelWidthsByDisplay[monitor.display] = nil
        fixture.applyUserResize( WindowId(1), live: false)
        check(
            near(controller.panelWidth(for: monitor), 200),
            "the release saves the interpreted boundary width"
        )
        let snapshot = fixture.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 200),
            "the boundary resize persists like a dock-side resize"
        )

        check(
            near(
                PanelController.panelWidthFromBoundaryDelta(-1000, currentWidth: 250, workAreaWidth: 1000),
                600
            ),
            "growing the dock past the 60% share clamps"
        )
        check(
            near(
                PanelController.panelWidthFromBoundaryDelta(1000, currentWidth: 250, workAreaWidth: 1000),
                160
            ),
            "shrinking the dock below the minimum clamps"
        )
    }

    mutating func cornerResizeMovesBothAxes() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let top = WindowRecord(
            windowID: WindowId(1),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 8, y: 8, width: 726, height: 388)
        )
        let bottom = WindowRecord(
            windowID: WindowId(2),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 8, y: 404, width: 726, height: 388)
        )
        let docked = WindowRecord(
            windowID: WindowId(10),
            pid: 222,
            element: element,
            appElement: element,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: Box(x: 742, y: 8, width: 250, height: 784)
        )
        fixture.register(top)
        fixture.register(bottom)
        fixture.register(docked)
        check(controller.adoptPanelWindowsIfVacant(), "fixture docks")
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: LayoutPolicy(visibleColumns: 2))
        workspace.state.columns[0].append(WindowId(2))
        fixture.relayout(monitor, animated: false)
        let origin = workspace.state
        check(
            near(fixture.lastAppliedFrame(of: WindowId(1))!.height, 388)
                && near(fixture.lastAppliedFrame(of: WindowId(2))!.y, 404),
            "fixture baseline: two equal rows in the boundary column"
        )

        top.frame = Box(x: 8, y: 8, width: 756, height: 448)
        fixture.applyUserResize( WindowId(1), live: true)
        check(
            near(controller.panelWidth(for: monitor), 220),
            "live corner tick: the right edge still drives the dock reservation"
        )
        let liveTop = fixture.lastAppliedFrame(of: WindowId(1))
        check(
            liveTop != nil && near(liveTop!.width, 756) && near(liveTop!.height, 448),
            "live corner tick: the row split follows the bottom edge in the same gesture"
        )
        check(
            near(fixture.lastAppliedFrame(of: WindowId(2))!.y, 464)
                && near(fixture.lastAppliedFrame(of: WindowId(2))!.height, 328),
            "live corner tick: the lower row gives the height back"
        )
        let liveDock = fixture.lastAppliedFrame(of: WindowId(10))
        check(
            liveDock != nil && near(liveDock!.x, 772) && near(liveDock!.width, 220),
            "live corner tick: the dock re-glues to the moving boundary"
        )

        workspace.state = origin
        controller.panelWidthsByDisplay[monitor.display] = nil
        fixture.applyUserResize( WindowId(1), live: false)
        check(
            near(controller.panelWidth(for: monitor), 220)
                && near(fixture.lastAppliedFrame(of: WindowId(1))!.height, 448),
            "release: both the dock width and the row split land together"
        )
        let snapshot = fixture.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 220),
            "release: the corner-driven boundary width persists"
        )
    }

    mutating func panelMultiSlotCycle() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            ),
            Config.PanelAppConfig(
                bundleIdentifier: "",
                ownerName: "kitty",
                titleContains: "overflow-panel",
                launchArgument: "--title overflow-panel second"
            ),
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        func record(_ id: WindowId, _ owner: String, _ title: String, parked: Bool) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
                ownerName: owner,
                title: title,
                classification: .tiled,
                frame: parked
                    ? Box(x: 999, y: 799, width: 300, height: 784)
                    : Box(x: 660, y: 8, width: 332, height: 784)
            )
        }
        fixture.register(record(WindowId(20), "kitty", "zsh — dotfiles", parked: false))
        check(!controller.adoptPanelWindowsIfVacant(), "an unfiltered-title kitty window docks nothing")

        fixture.register(record(WindowId(10), "Vivaldi", "Tabs", parked: true))
        fixture.register(record(WindowId(21), "kitty", "overflow-panel second", parked: true))
        check(controller.setPanel(.on), "setPanel(on) opens the multi-slot dock")
        check(
            controller.panelSelectedWindow() == WindowId(10) && controller.panel?.open == true,
            "slot 0 (Vivaldi) shows first"
        )
        check(controller.isPanelWindow(WindowId(21)), "the second kitty docks into slot 1")
        check(
            fixture.lastAppliedFrame(of: WindowId(21)) != nil
                && near(fixture.lastAppliedFrame(of: WindowId(21))!.x, 999),
            "the hidden slot's window parks bottom-right"
        )
        let reserved = fixture.tilingArea(for: monitor).width
        check(near(reserved, 1000 - 16 - 300 - 8), "the open dock reserves its strip")

        controller.cyclePanel(1)
        check(controller.panelSelectedWindow() == WindowId(21), "cycling selects the next slot")
        let dockFrame = controller.panelFrame(for: monitor)
        let shown = fixture.lastAppliedFrame(of: WindowId(21))
        check(
            shown != nil && near(shown!.x, dockFrame.x) && near(shown!.width, dockFrame.width),
            "the newly selected window takes the dock frame"
        )
        check(
            fixture.lastAppliedFrame(of: WindowId(10)) != nil
                && near(fixture.lastAppliedFrame(of: WindowId(10))!.x, 999),
            "the previous window parks"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, reserved),
            "cycling never changes the reservation"
        )

        controller.cyclePanel(1)
        check(controller.panelSelectedWindow() == WindowId(10), "cycling wraps forward to slot 0")
        controller.cyclePanel(-1)
        check(controller.panelSelectedWindow() == WindowId(21), "cycling wraps backward to the last slot")

        controller.cyclePanel(-1)
        controller.panelWindowDestroyed(WindowId(10))
        check(
            near(fixture.tilingArea(for: monitor).width, reserved),
            "freeing the shown slot while open keeps the reservation (recovery in flight)"
        )
        check(controller.isPanelWindow(WindowId(21)), "the other slot keeps its window")
    }

    mutating func panelReloadReconcilesSlots() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let vivaldi = Config.PanelAppConfig(
            bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        let kitty = Config.PanelAppConfig(
            bundleIdentifier: "", ownerName: "kitty", titleContains: "overflow-panel", launchArgument: "")
        func fixture(_ apps: [Config.PanelAppConfig]) -> Config {
            var config = Config()
            config.innerGap = 8
            config.outerGap = 8
            config.panel.widthFraction = 0
            config.panel.width = 300
            config.panel.apps = apps
            return config
        }
        let element = AXUIElementCreateSystemWide()
        func record(_ id: WindowId, _ owner: String, _ title: String) -> WindowRecord {
            WindowRecord(
                windowID: id,
                pid: 111,
                element: element,
                appElement: element,
                ownerName: owner,
                title: title,
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        }
        let tilingWidth = 1000.0 - 16 - 300 - 8

        let shorterFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]))
        let shorterController = shorterFixture.panel()
        let dock = shorterController.panelFrame(for: monitor)
        shorterFixture.register(record(WindowId(10), "Vivaldi", ""))
        shorterFixture.register(record(WindowId(11), "kitty", "overflow-panel"))
        check(shorterController.setPanel(.on), "fixture A: the two-slot dock opens")
        shorterController.cyclePanel(1)
        check(shorterController.panelSelectedWindow() == WindowId(11), "fixture A: the removed slot is the shown one")
        shorterController.togglePanelMaximize()
        check(shorterController.panelMaximized, "fixture A: the shown slot maximizes")

        let one = fixture([vivaldi])
        shorterFixture.reload(one)

        check(
            one.panel.apps.indices.contains(shorterController.panel?.selected ?? -1),
            "a reload that removes slots clamps the selection into the new list"
        )
        check(
            !shorterController.panelMaximized,
            "a reload that clamps the shown slot clears the maximize"
        )
        check(
            shorterController.panelShownFrame(for: monitor) == dock,
            "the clamped slot's frame is the dock box, not the maximize box"
        )
        check(
            (shorterController.panel?.windows ?? [:]).keys.allSatisfy { one.panel.apps.indices.contains($0) },
            "no dock slot survives that the new config does not define"
        )
        check(
            !shorterController.isPanelWindow(WindowId(11)),
            "the removed slot's window leaves the dock"
        )
        check(
            shorterFixture.lastAppliedFrame(of: WindowId(10)) == dock,
            "the clamped slot's window is written at the dock strip"
        )
        check(
            near(shorterFixture.tilingArea(for: monitor).width, tilingWidth),
            "a reload off a maximized dock reserves the strip again"
        )
        check(
            shorterFixture.lastAppliedFrame(of: WindowId(11)) == nil,
            "the removed window keeps no frame the dock wrote"
        )

        let staleFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]))
        let staleController = staleFixture.panel()
        staleFixture.register(record(WindowId(20), "Vivaldi", ""))
        check(staleController.setPanel(.on), "fixture B: the dock opens")
        staleController.panel?.selected = 1
        check(staleController.panelSelectedWindow() == nil, "fixture B: the selection points past the end")

        staleFixture.reload(fixture([vivaldi]))

        check(
            staleController.panel?.selected == 0 && staleController.panelSelectedWindow() == WindowId(20),
            "a stale past-the-end selection clamps onto the configured slot's window"
        )
        check(
            staleFixture.lastAppliedFrame(of: WindowId(20)) == dock,
            "the clamped window keeps the dock frame instead of being parked"
        )
        check(
            near(staleFixture.tilingArea(for: monitor).width, tilingWidth),
            "the shown dock reserves its strip again after the clamp"
        )

        let vacantFixture = RegionKernelFixture(monitors: [monitor], config: fixture([vivaldi, kitty]))
        let vacantController = vacantFixture.panel()
        vacantFixture.register(record(WindowId(21), "kitty", "overflow-panel"))
        let fresh = record(WindowId(22), "Vivaldi", "")
        fresh.frame = Box(x: 40, y: 100, width: 300, height: 200)
        vacantFixture.register(fresh)
        vacantController.panel = Engine.PanelState(windows: [1: WindowId(21)], selected: 1, open: true)
        vacantController.togglePanelMaximize()
        check(vacantController.panelMaximized, "fixture C: the shown slot maximizes")
        vacantController.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        vacantFixture.reload(fixture([vivaldi]))

        check(
            vacantController.panel?.selected == 0 && vacantController.panel?.open == true,
            "a vacant clamp keeps the open dock on the remaining slot"
        )
        check(
            !vacantController.panelMaximized,
            "a vacant clamp clears the maximize with the slot it replaced"
        )
        check(
            vacantController.panelContentSince != nil && vacantController.panelLaunchPending,
            "a vacant clamp arms the content recovery and its launch wait"
        )
        check(
            !vacantController.isPanelWindow(WindowId(22)) && vacantController.panel?.windows[0] == nil,
            "a reload clamp refills under the background rule and leaves a fresh window out of the dock"
        )
        check(
            near(vacantFixture.tilingArea(for: monitor).width, tilingWidth),
            "the strip stays reserved while the vacated slot refills"
        )
        vacantController.panelRecoverySweep(now: (vacantController.panelContentSince ?? 0) + PanelController.panelRecoveryTimeout)
        check(
            vacantController.panel?.open != true && near(vacantFixture.tilingArea(for: monitor).width, 1000.0 - 16),
            "the give-up sweep still closes the dock and releases the strip"
        )
    }

    mutating func panelTitleDecisionHoldsTiling() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(ownerName: "kitty", titleContains: "overflow-panel")
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(10),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 660, y: 8, width: 332, height: 784)
        )
        fixture.register(record)

        check(
            controller.panelWantsTitleDecision(record, titleKnown: false),
            "unknown-title window of a filtered slot is held"
        )
        fixture.heldRegionWindows.insert(WindowId(10))
        check(
            controller.adoptPanelWindowsIfVacant() == false,
            "the sweep leaves held windows alone"
        )

        record.title = "overflow-panel second"
        fixture.titleKnown(WindowId(10))
        check(
            controller.panelSelectedWindow() == WindowId(10) || controller.panel?.windows[0] == WindowId(10),
            "a matching title docks the held window into its slot"
        )
        check(
            fixture.heldRegionWindows.isEmpty,
            "the hold clears after the decision"
        )

        let ordinary = WindowRecord(
            windowID: WindowId(11),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 40, y: 8, width: 332, height: 784)
        )
        fixture.register(ordinary)
        fixture.heldRegionWindows.insert(WindowId(11))
        ordinary.title = "~/github/dotfiles"
        fixture.titleKnown(WindowId(11))
        let workspace = fixture.workspaces(for: monitor.id)[0]
        check(
            workspace.state.columns.flatMap { $0 }.contains(WindowId(11)),
            "a non-matching title tiles the held window normally"
        )
    }

    mutating func panelKnownTitleDecidesAtIntake() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "net.kovidgoyal.kitty",
                ownerName: "kitty",
                titleContains: "overflow-panel",
                launchArgument: "--single-instance --title overflow-panel"
            )
        ]
        let element = AXUIElementCreateApplication(993_002)
        func kernel() -> (fixture: RegionKernelFixture, controller: PanelController) {
            let fixture = RegionKernelFixture(monitors: [monitor], config: config)
            fixture.readPointerLocation = { Point(x: 200, y: 200) }
            return (fixture, fixture.panel())
        }
        func draft(_ id: WindowId, title: String?) -> NewWindowDraft {
            NewWindowDraft(
                windowID: id,
                pid: 993_002,
                element: element,
                appElement: element,
                ownerName: "kitty",
                title: title,
                classification: .tiled,
                frame: Box(x: 100, y: 100, width: 400, height: 400)
            )
        }
        defer {
            FocusController.cancelPendingFocus()
            AXKernel.retireLane(for: 993_002)
        }

        let createdMade = kernel()
        let createdFixture = createdMade.fixture
        let createdController = createdMade.controller
        let ordinary: WindowId = 950_201
        createdFixture.windowCreated(ordinary, draft: draft(ordinary, title: "~/github/dotfiles"))
        createdFixture.flushWrites()
        let workspace = createdFixture.workspaces(for: monitor.id)[0]
        check(
            workspace.state.columns.flatMap { $0 }.contains(ordinary),
            "a known-title window of the panel app that does not carry the marker is tiled, not held"
        )
        check(
            createdFixture.lastAppliedFrame(of: ordinary) == createdFixture.tilingArea(for: monitor),
            "the known-title window is written at its tiling slot"
        )

        let scannedMade = kernel()
        let scannedFixture = scannedMade.fixture
        let scannedController = scannedMade.controller
        let found: WindowId = 950_202
        let record = WindowRecord(
            windowID: found,
            pid: 993_002,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "~/github/dotfiles",
            classification: .tiled,
            frame: Box(x: 100, y: 100, width: 400, height: 400)
        )
        scannedFixture.register(record)
        scannedFixture.newcomer(record)
        scannedFixture.flushWrites()
        check(
            scannedFixture.assignment(of: found) != nil,
            "a scanned known-title window of the panel app is tiled, not held"
        )
        check(
            scannedFixture.lastAppliedFrame(of: found) == scannedFixture.tilingArea(for: monitor),
            "the scanned known-title window is written at its tiling slot"
        )

        let dockedMade = kernel()
        let dockedFixture = dockedMade.fixture
        let dockedController = dockedMade.controller
        dockedController.panel = Engine.PanelState(windows: [:], selected: 0, open: true)
        let dedicated: WindowId = 950_203
        dockedFixture.windowCreated(dedicated, draft: draft(dedicated, title: "overflow-panel — second"))
        dockedFixture.flushWrites()
        check(dockedController.isPanelWindow(dedicated), "a known marker title docks into its vacant slot")
        check(
            dockedFixture.lastAppliedFrame(of: dedicated) == dockedController.panelFrame(for: monitor),
            "the docked window is written at the dock strip"
        )
    }

    /// The panel's dock is the build's reserved region; a plugin reaching it
    /// through the host fills it or returns it to the dock, set rather than toggled.
    mutating func panelReservedRegionFillIsIdempotent() {
        let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "self-test")]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        fixture.replaceMonitorsPreservingContexts([monitor])
        fixture.register(Self.isolatedRecord(WindowId(10), on: monitor, space: 7))
        controller.panel = Engine.PanelState(windows: [0: WindowId(10)], selected: 0, open: true)
        fixture.focusedWindowID = WindowId(10)
        let host = fixture.host
        check(host.reservedRegionMonitor(window: WindowId(10), at: nil) == monitor.id,
              "a focused panel window reports its monitor as the reserved region")
        fixture.focusedWindowID = nil
        check(host.reservedRegionMonitor(window: nil, at: nil) == nil, "no panel focus and no pointer report no region")
        let dock = controller.panelFrame(for: monitor)
        check(host.reservedRegionMonitor(window: nil, at: Point(x: dock.x + dock.width / 2, y: dock.y + dock.height / 2)) == monitor.id,
              "the pointer over the dock reports its monitor as the reserved region")
        check(host.reservedRegionMonitor(window: nil, at: Point(x: 300, y: 700)) == nil,
              "the pointer over the columns reports no region")
        for (action, expected) in [(FillAction.off, false), (.on, true), (.on, true), (.off, false), (.off, false)] {
            host.setReservedRegionFill(action, on: monitor.id)
            check(controller.panelMaximized == expected, "reserved region fill \(action) sets, rather than toggles, its state")
        }
        let before = controller.panelMaximized
        host.setReservedRegionFill(.toggle, on: monitor.id + 1)
        check(controller.panelMaximized == before, "a fill on a monitor without the dock changes nothing")
    }

    mutating func panelMaximizeCoversTiling() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0
        config.panel.width = 300
        config.panel.apps = [
            Config.PanelAppConfig(ownerName: "Vivaldi"),
            Config.PanelAppConfig(ownerName: "kitty", titleContains: "overflow-panel"),
        ]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let element = AXUIElementCreateSystemWide()
        for (id, owner, title) in [
            (WindowId(10), "Vivaldi", ""),
            (WindowId(21), "kitty", "overflow-panel second"),
        ] {
            fixture.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: owner,
                    title: title,
                    classification: .tiled,
                    frame: Box(x: 999, y: 799, width: 300, height: 784)
                )
            )
        }
        _ = controller.setPanel(.on)
        check(controller.panelSelectedWindow() == WindowId(10), "slot 0 shows")
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "open dock reserves its strip"
        )

        controller.togglePanelMaximize()
        check(controller.panelMaximized, "toggle maximizes the shown panel window")
        let full = fixture.tilingArea(for: monitor)
        check(
            near(full.width, 1000 - 16) && near(full.x, 8),
            "maximized panel reserves nothing (tiling area expands underneath)"
        )
        let frame = fixture.lastAppliedFrame(of: WindowId(10))
        check(
            frame != nil && near(frame!.x, 8) && near(frame!.width, 1000 - 16),
            "the maximized panel covers the whole outer-gap-inset work area"
        )

        controller.togglePanelMaximize()
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "unmaximize restores the reservation"
        )
        let docked = fixture.lastAppliedFrame(of: WindowId(10))
        check(
            docked != nil && near(docked!.x, 1000 - 8 - 300),
            "unmaximize re-glues the window to the dock box"
        )

        controller.togglePanelMaximize()
        let witness = WindowRecord(
            windowID: WindowId(31),
            pid: 333,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "witness",
            classification: .tiled,
            frame: Box(x: 8, y: 8, width: 700, height: 784)
        )
        fixture.register(witness)
        let witnessWorkspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&witnessWorkspace.state, WindowId(31), nil, policy: LayoutPolicy(visibleColumns: 2))
        fixture.relayout(monitor, animated: false)
        let maximizedWitness = fixture.lastAppliedFrame(of: WindowId(31))
        check(
            maximizedWitness != nil && near(maximizedWitness!.width, 1000 - 16),
            "the tiled witness spans the maximize-expanded tiling area"
        )
        controller.cyclePanel(1)
        check(
            !controller.panelMaximized,
            "switching slots clears the panel maximize"
        )
        check(
            near(fixture.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "after the slot switch the new window docks at the reserved strip"
        )
        let cycledWitness = fixture.lastAppliedFrame(of: WindowId(31))
        check(
            cycledWitness != nil && near(cycledWitness!.width, 1000 - 16 - 300 - 8),
            "cycling off a maximized panel republishes the tiled frames at the reserved width immediately"
        )
    }

    mutating func panelSnapshotSurvivesPanelFocus() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
        let controller = fixture.panel()
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: fixture.modelPolicy())
        fixture.focusedWindowID = WindowId(1)
        controller.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: true)
        fixture.focusedWindowID = WindowId(99)

        let snapshot = fixture.snapshotForPersistence()
        check(
            snapshot.focusedWindowID == nil,
            "the docked window is dropped from snapshot focus (outside the membership graph)"
        )
        check(StatePersistence.isValid(snapshot), "snapshot with panel focus stays valid")
    }

    /// A window another plugin holds is no candidate for the dock, though its slot is free.
    mutating func panelDoesNotAdoptAClaimedWindow() {
        let monitor = panelSuiteDisplay(927, x: 927_000)
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let dock = panelSuiteRecord(WindowId(927_001), on: monitor, space: 7, owner: "Vivaldi")
        fixture.register(dock)
        check(controller.canAdoptPanel(dock), "fixture: an unclaimed window is a candidate")
        fixture.claimFloatingWindow(dock.windowID, owner: "caps-overlay")
        check(!controller.canAdoptPanel(dock), "the panel does not adopt a claimed window")
        fixture.releaseFloatingWindow(dock.windowID, owner: "caps-overlay")
        check(controller.canAdoptPanel(dock), "released, the window is a candidate again")
    }

    /// The follow-mouse memo is keyed by what the owner answers: a recovery or a pending
    /// launch in flight changes the key, so the mouse is asked again.
    mutating func panelRecoveryAgesTheFollowMouseKey() {
        let fixture = RegionKernelFixture(config: Config())
        let controller = fixture.panel()
        let base = fixture.region.regionFocusKey
        controller.panelContentSince = 1
        let recovering = fixture.region.regionFocusKey
        check(
            recovering != base,
            "follow-mouse memo: panel recovery in flight invalidates the key"
        )
        controller.panelContentSince = nil
        controller.panelLaunchPending = true
        check(
            fixture.region.regionFocusKey != base && fixture.region.regionFocusKey != recovering,
            "follow-mouse memo: panel launch pending invalidates the key on its own"
        )
    }

    /// The daemon's exit gives a closed panel's window its place instead of its parked frame.
    mutating func panelShutdownUnparksItsWindows() {
        let monitor = panelSuiteDisplay(1, x: 0)
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        let dock = panelSuiteRecord(
            WindowId(996_001), on: monitor, owner: "Vivaldi",
            frame: Box(x: monitor.frame.x + 742, y: 8, width: 250, height: 784), pid: 111)
        fixture.register(dock)
        check(controller.adoptPanelWindowsIfVacant(), "fixture: the dock adopts its window")
        _ = controller.setPanel(.off)
        check(fixture.isParked(dock.windowID), "fixture: the closed panel's window is parked")
        fixture.shutdownRestore()
        let restored = fixture.lastAppliedFrame(of: dock.windowID) ?? Box()
        check(
            !fixture.isParked(dock.windowID)
                && restored == restored.clamped(into: monitor.frame) && restored.width > 1,
            "shutdown gives a closed panel's window its place on the display (got \(restored))"
        )
    }

    /// A Space the owner never archived a width for hands the display back to the configured
    /// width.
    mutating func panelWidthReturnsToTheConfiguredOne() {
        let monitor = panelSuiteDisplay(901, x: 100_000)
        var config = Config()
        config.panel.widthFraction = 0.25
        config.panel.apps = []
        let fixture = RegionKernelFixture(monitors: [monitor], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]

        fixture.commitSpaceChange(to: 8, on: monitor.id)
        controller.panelWidthsByDisplay[monitor.display] = 600
        check(near(controller.panelWidth(for: monitor), 600), "fixture: the new Space carries a saved dock width")

        fixture.commitSpaceChange(to: 7, on: monitor.id)
        check(
            near(controller.panelWidth(for: monitor), 250),
            "returning to a Space with no saved width clears the display's saved width"
        )
    }

    /// Docking stamps the window with the Space of the dock's display, not the focused one.
    mutating func panelUsesDockDisplaySpace() {
        let primary = panelSuiteDisplay(901, x: 0)
        let secondary = panelSuiteDisplay(902, x: 1000)
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let fixture = RegionKernelFixture(monitors: [primary, secondary], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 8
        fixture.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        let dock = panelSuiteRecord(
            WindowId(991_041), on: primary, owner: "Vivaldi", frame: controller.panelFrame(for: primary), pid: 991_001)
        fixture.register(dock)
        _ = controller.adoptPanel(dock)
        check(dock.spaceID == 7, "panel ownership is stamped with the dock display's Space even when another display holds focus")
        check(fixture.belongsToActiveSpace(dock), "dock on the non-focused visible display remains writable")
    }

    /// A dock on the display its window occupies reserves nothing elsewhere, and never forges
    /// a Space tag to dock.
    mutating func panelAdmissionFollowsTheDockedWindowDisplay() {
        let primary = panelSuiteDisplay(901, x: 0)
        let secondary = panelSuiteDisplay(902, x: 1000)
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Routing fixture", titleContains: "dedicated")]
        let fixture = RegionKernelFixture(monitors: [primary, secondary], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 8
        fixture.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        fixture.readPointerLocation = { Point(x: 1200, y: 200) }
        let record = panelSuiteRecord(
            WindowId(992_141), on: secondary, space: 8, owner: "Routing fixture", title: "dedicated", pid: 992_001)
        fixture.register(record)
        check(fixture.belongsToActiveSpace(record), "secondary-display candidate is visible")
        fixture.adopt(record)
        check(controller.isPanelWindow(record.windowID), "the panel docks a window on the display that window occupies")
        check(controller.panelMonitor()?.id == secondary.id, "the dock moves the panel to that display")
        check(fixture.belongsToActiveSpace(record), "docked panel keeps candidate membership")
        check(fixture.regionReservation?.monitor != primary.id, "docking on the secondary display reserves nothing on the primary")
        check(record.spaceID == 8, "panel adoption never retags the window to pretend AX moved it between Spaces")
        record.spaceID = nil
        record.offScreen = false
        fixture.spaceOfDisplay = [primary.id: 7]
        check(!controller.adoptPanel(record) && record.spaceID == nil, "unlearned secondary Space cannot authorize a primary dock or forge the primary tag")
        let target = fixture.admissionTarget(for: record)
        check(target?.monitor.id == secondary.id && target?.space == nil, "own-display admission keeps unlearned membership unknown until observed")
    }

    /// A resize of the dock's window that the display's loss cancels writes the pre-gesture
    /// width back, and the width follows its display to a new runtime id.
    mutating func panelWidthSurvivesDisplayLoss() {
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
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let fixture = RegionKernelFixture(monitors: [a, b], config: config)
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [a.id: 7, b.id: 8]
        let dock = panelSuiteRecord(
            WindowId(992_201), on: a, owner: "Vivaldi",
            frame: Box(x: a.frame.x + 742, y: 8, width: 250, height: 784), pid: 992_001)
        fixture.register(dock)
        check(controller.adoptPanelWindowsIfVacant(), "fixture: the dock adopts its window")
        dock.frame = Box(x: a.frame.x + 392, y: 8, width: 600, height: 784)
        controller.applyPanelUserResize(dock.windowID)
        check(near(controller.panelWidth(for: a), 600), "fixture: the dock carries a saved width")

        fixture.beginResize(dock.windowID)
        dock.frame = Box(x: a.frame.x + 832, y: 8, width: 160, height: 784)
        controller.previewPanelUserResize(dock.windowID)
        check(near(controller.panelWidth(for: a), 160), "fixture: the live preview moves the saved width")

        _ = fixture.updateDisplayContexts(to: [b])
        check(!fixture.hasActiveDrags, "a lost display cancels the resize gesture")
        check(
            near(controller.panelWidth(for: a), 600),
            "the cancelled resize writes the pre-gesture width back under the gesture display"
        )

        let returned = MonitorInfo(id: 911, workArea: a.workArea, frame: a.frame, uuid: a.uuid)
        _ = fixture.updateDisplayContexts(to: [b, returned])
        check(
            near(controller.panelWidth(for: returned), 600),
            "the restored width follows the display to its new runtime id"
        )
    }

    /// A docked window whose frame never lands reports its give-up; destroying the window
    /// forgets the record, frees the slot and drops the report.
    mutating func deliveryPanelDestroyDropsGiveUp() {
        let monitor = panelSuiteDisplay(913, x: 109_000)
        let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let id: WindowId = 999_101
        let record = panelSuiteRecord(id, on: monitor, space: 7, pid: 999_100)
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)

        fixture.relayout(monitor, animated: false)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, fixture.gaveUpWrites != [id] {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            fixture.gaveUpWrites == [id],
            "a docked window whose frame never lands reports its give-up"
        )

        controller.panelWindowDestroyed(id)
        check(
            fixture.record(id) == nil && controller.panel?.windows[0] == nil,
            "the dock destroy path forgets the record and frees its slot"
        )
        check(
            fixture.gaveUpWrites == [],
            "destroying the docked window drops its give-up report"
        )
    }

    /// The record going drops the give-up with it, so the rebuilt window starts clean.
    mutating func deliveryRebuiltPanelWindowDropsGiveUp() {
        let monitor = panelSuiteDisplay(914, x: 110_000)
        let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
        let controller = fixture.panel()
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 999_200
        let id: WindowId = 999_201
        let record = panelSuiteRecord(id, on: monitor, space: 7, pid: pid)
        fixture.register(record)
        controller.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)

        fixture.relayout(monitor, animated: false)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, fixture.gaveUpWrites != [id] {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            fixture.gaveUpWrites == [id],
            "a rebuilt docked window's frame never lands and reports its give-up"
        )

        fixture.forgetRecord(id)
        let rebuilt = panelSuiteRecord(id, on: monitor, space: 7, pid: pid)
        fixture.register(rebuilt)
        check(
            controller.panel?.windows[0] == id && fixture.gaveUpWrites == [],
            "the record forget drops the give-up with the record"
        )
    }
}
