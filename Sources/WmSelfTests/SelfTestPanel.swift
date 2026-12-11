@testable import WmCore
import AppKit
import CoreGraphics
import Foundation

private final class PanelLaunchCounter {
    var count = 0
}

extension SelfTest {
    static func budgetMonitor() -> MonitorInfo {
        MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
    }

    static func budgetConfig() -> Config {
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

    static func budgetWindow(_ id: Int) -> WindowRecord {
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

    @discardableResult
    static func dockBudgetWindow(_ engine: Engine, _ id: Int) -> Bool {
        let record = budgetWindow(id)
        engine.catalog.register(record)
        return engine.adoptPanel(record)
    }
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
            !Engine.panelRecordMatches(
                record: record(owner: "Vivaldi"),
                bundleIdentifier: "com.vivaldi.Vivaldi",
                ownerName: ""
            ),
            "bundle-id-only config never matches a window without a bundle id"
        )
        check(
            Engine.panelRecordMatches(
                record: record(owner: "Vivaldi"),
                bundleIdentifier: "com.vivaldi.Vivaldi",
                ownerName: "Vivaldi"
            ),
            "owner-name fallback matches the window-server owner"
        )
        check(
            !Engine.panelRecordMatches(
                record: record(owner: "kitty"),
                bundleIdentifier: "",
                ownerName: "Vivaldi"
            ),
            "owner-name mismatch does not match"
        )
        check(
            !Engine.panelRecordMatches(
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

        let engine = Self.engineFixture(monitors: [display], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7]
        let launched = launchWindow(WindowId(9_910_001))
        engine.catalog.register(launched)
        engine.panelLaunchPending = true
        engine.adoptCreatedWindow(launched)
        check(
            engine.tiledAssignment(of: launched.windowID) == nil
                && engine.regionHolds(launched.windowID),
            "a panel window that reports its title after mapping waits instead of tiling as a column"
        )
        launched.title = "overflow-panel"
        engine.regionTitleKnown(launched.windowID)
        check(
            engine.panelSelectedWindow() == launched.windowID
                && engine.tiledAssignment(of: launched.windowID) == nil,
            "the late title marker docks the panel window outside every column"
        )

        let timed = Self.timedFixture(monitors: [display], config: config)
        let silentEngine = timed.engine
        silentEngine.activeSpaceID = 7
        silentEngine.spaceOfDisplay = [display.id: 7]
        let silent = launchWindow(WindowId(9_910_002))
        silentEngine.catalog.register(silent)
        silentEngine.panelLaunchPending = true
        silentEngine.adoptCreatedWindow(silent)
        check(
            silentEngine.regionHolds(silent.windowID),
            "fixture: a title-less panel window waits on its grace deadline"
        )
        check(timed.deadlines.armedDelays.last == Engine.panelTitleGraceSeconds,
              "fixture: the wait for a title is one deadline of the grace period")
        timed.deadlines.fireAll()
        check(
            !silentEngine.regionHolds(silent.windowID)
                && silentEngine.tiledAssignment(of: silent.windowID) != nil,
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
        let engine = Self.engineFixture(monitors: [display], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7]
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
        engine.catalog.register(first)
        engine.catalog.register(second)
        engine.catalog.register(third)
        engine.transitionExtension = ScriptedTransitions()
        Self.holdTransition([third.windowID], on: display.id, in: engine)
        for record in [first, second, third] { engine.adoptCreatedWindow(record) }
        check(
            engine.deferred.regionClaims == [first.windowID, second.windowID, third.windowID]
                && [first, second, third].allSatisfy { engine.assignment(of: $0.windowID) == nil },
            "three panel windows seen during a transition wait without taking a column"
        )
        engine.stopTransitions(on: display.id)
        engine.drainPendingAdoptions(on: display.id)
        check(
            engine.isPanelWindow(first.windowID) && engine.isPanelWindow(second.windowID)
                && engine.deferred.regionClaims.isEmpty,
            "once the transition ends every waiting claim the panel can honour docks"
        )
        check(
            !engine.isPanelWindow(third.windowID) && engine.assignment(of: third.windowID) != nil,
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
        let engine = Self.engineFixture(monitors: [display], config: config)
        engine.panelLaunch = { _, _ in }
        let element = AXUIElementCreateApplication(993_004)
        let dock = WindowRecord(
            windowID: WindowId(9_930_001), pid: 993_004, element: element, appElement: element,
            ownerName: "kitty", title: "overflow-panel", classification: .tiled,
            frame: Box(x: 330_000 + 660, y: 8, width: 332, height: 784)
        )
        dock.offScreen = false
        engine.catalog.register(dock)
        check(
            engine.region.regionMonitor == nil && engine.region.regionReservation == nil
                && engine.region.regionWindows.isEmpty && engine.deferred.regionHolds.isEmpty
                && engine.region.cover(of: display.workArea, on: display) == nil
                && !engine.isOwned(dock.windowID),
            "an owner that docks nothing answers nothing"
        )
        check(
            near(engine.tilingArea(for: display).width, display.workArea.width - 2 * config.outerGap),
            "the kernel lays the whole work area out while nothing is docked"
        )
        check(engine.setPanel(.on), "fixture: the dock opens on the window's display")
        check(
            engine.region.regionMonitor == display.id
                && engine.region.regionReservation?.reserves == true
                && engine.region.regionWindows == [dock.windowID]
                && engine.region.cover(of: display.workArea, on: display) != nil
                && engine.isOwned(dock.windowID),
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
        let engine = Self.engineFixture(monitors: [dockDisplay, farDisplay], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [dockDisplay.id: 7, farDisplay.id: 7]
        engine.panelLaunch = { _, _ in }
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
        engine.catalog.register(docked)
        check(engine.setPanel(.on), "fixture: the dock opens on the first display")
        check(engine.region.regionMonitor == dockDisplay.id, "fixture: the region is docked away from the second display")

        let late = window(WindowId(9_940_002), on: farDisplay)
        engine.catalog.register(late)
        engine.transitionExtension = ScriptedTransitions()
        Self.holdTransition([late.windowID], on: farDisplay.id, in: engine)
        engine.adoptCreatedWindow(late, titleKnown: false)
        engine.regionTitleKnown(late.windowID)
        check(
            engine.deferred.regionClaims == [late.windowID] && !engine.isPanelWindow(late.windowID),
            "a title that ends its wait during a slide on the window's display defers the claim"
        )
        engine.stopTransitions(on: farDisplay.id)
        engine.drainPendingAdoptions(on: farDisplay.id)
        check(
            engine.isPanelWindow(late.windowID) && engine.deferred.regionClaims.isEmpty,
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
        let marked = Self.engineFixture(monitors: [display], config: markedConfig("overflow-panel"))
        marked.activeSpaceID = 7
        marked.spaceOfDisplay = [display.id: 7]
        let marker = scanWindow(WindowId(9_930_001), title: "overflow-panel")
        marked.catalog.register(marker)
        marked.region.settle(now: marked.clock(), changed: false, locations: nil)
        check(!marked.isPanelWindow(marker.windowID), "a tick that found nothing changed claims no window")
        marked.region.settle(now: marked.clock(), changed: true, locations: nil)
        check(marked.isPanelWindow(marker.windowID), "a pass claims the vacant slot from a marked window")

        let plain = Self.engineFixture(monitors: [display], config: markedConfig(""))
        plain.activeSpaceID = 7
        plain.spaceOfDisplay = [display.id: 7]
        let unmarked = scanWindow(WindowId(9_930_002), title: "")
        plain.catalog.register(unmarked)
        plain.region.settle(now: plain.clock(), changed: true, locations: nil)
        check(!plain.isPanelWindow(unmarked.windowID), "a pass leaves an unmarked window alone")
        plain.region.claimVacant(explicit: true, locations: nil)
        check(plain.isPanelWindow(unmarked.windowID), "the user's request claims it")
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
        let engine = Self.engineFixture(monitors: [display], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7]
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
        engine.catalog.register(record)
        engine.adoptCreatedWindow(record)
        engine.setPanel(.on)
        check(engine.panelSelectedWindow() == record.windowID, "fixture: the panel shows the window")
        let dockWidth = engine.panelWidth(for: display)

        engine.changes.beginResize(record.windowID)
        record.frame.width = dockWidth + 120
        engine.region.resizePreviewed(record.windowID)
        let previewed = engine.panelWidth(for: display)
        check(previewed > dockWidth, "a preview of the user's resize widens the dock")
        engine.changes.cancelContext(on: display.id)
        check(engine.panelWidth(for: display) == dockWidth, "a cancelled gesture puts the width back")

        record.frame.width = dockWidth + 120
        engine.region.resizePreviewed(record.windowID)
        let unbegun = engine.panelWidth(for: display)
        engine.changes.cancelContext(on: display.id)
        check(unbegun > dockWidth && engine.panelWidth(for: display) == unbegun,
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
        let engine = Self.engineFixture(monitors: [display, other], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7, other.id: 7]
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
        engine.catalog.register(record)
        engine.adoptCreatedWindow(record)
        engine.setPanel(.on)
        let width = engine.panelWidth(for: display)
        engine.panelController.panelWidthsByDisplay[display.display] = width + 100

        let archived = engine.snapshotSpaceContext(for: display.id)
        engine.setPanel(.off)
        engine.panelController.clearPanel()
        check(engine.panel == nil, "fixture: the dock is gone")
        engine.installSpaceContext(archived, for: display.id)
        check(engine.panel?.open == true && engine.panel?.windows[0] == record.windowID
              && engine.panelWidth(for: display) == width + 100,
              "the archived context brings the open dock and its width back")

        let bare = engine.snapshotSpaceContext(for: other.id)
        engine.installSpaceContext(bare, for: display.id)
        check(engine.panel == nil && engine.panelWidth(for: display) != width + 100,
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
        func docked(_ engine: Engine, _ ids: [WindowId]) -> [WindowRecord] {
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
                engine.catalog.register(record)
                engine.adoptCreatedWindow(record)
                return record
            }
        }
        let display = Self.isolatedDisplay(917, x: 320_000)
        let engine = Self.engineFixture(monitors: [display], config: config(2))
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7]
        docked(engine, [WindowId(9_960_001), WindowId(9_960_002)])
        var changes = 0
        engine.regionChanged.add { changes += 1 }
        check(engine.panel?.open != true, "fixture: the dock is closed")
        engine.region.setOpen(.toggle)
        check(engine.panel?.open == true && changes > 0, "a toggle opens the dock and tells the observers")
        let before = changes
        engine.region.cycle(1)
        check(engine.panel?.selected == 1 && changes > before, "a cycle selects the next slot and tells them too")
        engine.region.setOpen(.off)
        check(engine.panel?.open == false, "off closes it")

        let single = Self.engineFixture(monitors: [display], config: config(1))
        single.activeSpaceID = 7
        single.spaceOfDisplay = [display.id: 7]
        docked(single, [WindowId(9_960_003)])
        single.region.setOpen(.toggle)
        single.region.cycle(1)
        check(single.panel?.selected == 0, "a cycle on one slot keeps it selected")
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
            near(Engine.slideCoverRegion(workArea: workArea, dockLeftEdge: nil).width, 1000),
            "closed dock keeps the full work-area cover"
        )
        check(
            near(Engine.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).width, 742)
                && near(Engine.slideCoverRegion(workArea: workArea, dockLeftEdge: 742).x, 0),
            "open dock clamps the cover's right edge to the dock's left edge"
        )
        check(
            near(Engine.slideCoverRegion(workArea: workArea, dockLeftEdge: 50).width, 1000),
            "floored dock width keeps the full work-area cover"
        )
        let offset = Box(x: 100, y: 20, width: 1000, height: 800)
        check(
            near(Engine.slideCoverRegion(workArea: offset, dockLeftEdge: 842).width, 742)
                && near(Engine.slideCoverRegion(workArea: offset, dockLeftEdge: 842).x, 100)
                && near(Engine.slideCoverRegion(workArea: offset, dockLeftEdge: 842).y, 20),
            "offset monitors keep their origin; only the width shrinks"
        )
    }

    mutating func panelFrameGeometry() {
        let frame = Engine.panelFrame(
            workArea: Box(x: 100, y: 20, width: 1000, height: 800),
            outerGap: 8,
            width: 420
        )
        check(
            near(frame.x, 100 + 1000 - 8 - 420) && near(frame.y, 28)
                && near(frame.width, 420) && near(frame.height, 784),
            "panel frame docks against the inset right edge at full inset height"
        )
        let degenerate = Engine.panelFrame(
            workArea: Box(x: 0, y: 0, width: 100, height: 100),
            outerGap: 60,
            width: 420
        )
        check(degenerate.height >= 1, "panel frame keeps a positive height on tiny work areas")
    }

    mutating func panelWidthFractionRules() {
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0.25, absolute: 420),
                378
            ),
            "fraction width is one quarter of the work area"
        )
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 1512, fraction: 0, absolute: 420),
                420
            ),
            "zero fraction selects the absolute width"
        )
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 500, fraction: 0.25, absolute: 420),
                160
            ),
            "tiny screens clamp to the minimum usable dock width"
        )
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 5000, fraction: 0.6, absolute: 420),
                3000
            ),
            "wide screens respect the configured fraction up to the clamp"
        )
    }

    mutating func panelConfiguredWidthRules() {
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 4096),
                Engine.clampedPanelWidth(4096, workAreaWidth: 1920)
            ),
            "an absolute width wider than the work area answers the drag band"
        )
        check(
            near(
                Engine.panelEffectiveWidth(workAreaWidth: 1920, fraction: 0, absolute: 300),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor, other])
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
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
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: engine.modelPolicy())

        let plain = engine.tilingArea(for: monitor)
        check(
            near(plain.width, 1000 - 16) && near(plain.x, 8),
            "vacant dock reserves nothing"
        )

        engine.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: false)
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16),
            "closed dock reserves nothing"
        )
        check(
            engine.slideCoverRegion(for: monitor) == nil,
            "a closed dock needs no slide cover"
        )

        engine.panel?.open = true
        let reserved = engine.tilingArea(for: monitor)
        check(
            near(reserved.width, 1000 - 16 - 300 - 8) && near(reserved.x, 8),
            "open dock subtracts panel width + inner gap from the tiling area"
        )
        check(
            near(engine.tilingArea(for: other).width, 800 - 16),
            "only the dock-owning monitor reserves"
        )
        check(
            engine.slideCoverRegion(for: monitor).map { near($0.x + $0.width, engine.panelFrame(for: monitor).x) } == true,
            "open dock's slide cover ends at the dock frame's left edge"
        )
        check(
            engine.slideCoverRegion(for: other) == nil,
            "only the dock-owning monitor has a slide cover"
        )

        let single = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(1)]
        check(
            single != nil && near(single!.width, reserved.width) && near(single!.height, reserved.height),
            "a single window fills the narrowed tiling area exactly"
        )

        engine.panelWindowDestroyed(WindowId(99))
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "destroying the shown docked window while open keeps the reservation (recovery holds it)"
        )
        check(
            engine.panel?.open == true && engine.panelContentSince != nil,
            "destroy-while-open leaves the dock open with recovery in flight"
        )
        engine.panelRecoverySweep(now: (engine.panelContentSince ?? 0) + 16)
        check(
            engine.panel?.open != true,
            "the give-up sweep closes the dock once the recovery timeout passes"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(vivaldi(WindowId(10), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(engine.setPanel(.on), "fixture docks and opens the panel")
        check(engine.panelSelectedWindow() == WindowId(10), "fixture baseline: the shown slot holds a window")

        engine.panelWindowDestroyed(WindowId(10))
        check(
            engine.panel?.open == true && engine.panelContentSince != nil,
            "destroy of the shown window while open keeps the dock open with recovery in flight"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "the reservation holds while recovery is in flight"
        )

        let replacement = vivaldi(WindowId(12), frame: Box(x: 100, y: 100, width: 300, height: 400))
        engine.catalog.register(replacement)
        check(engine.adoptPanel(replacement), "a new matching record docks into the vacant shown slot")
        check(
            engine.panelContentSince == nil && engine.panelSelectedWindow() == WindowId(12),
            "adoption clears the recovery and becomes the shown dock content"
        )

        engine.setPanel(.off)
        engine.catalog.forget(WindowId(12))
        engine.panelWindowDestroyed(WindowId(12))
        check(
            engine.panelContentSince == nil && engine.panel?.open != true,
            "destroy while closed starts no recovery (the dock stays closed)"
        )
        check(engine.panelSelectedWindow() == nil, "destroy while closed frees the slot")

        engine.catalog.register(vivaldi(WindowId(14), frame: Box(x: 999, y: 799, width: 300, height: 784)))
        check(engine.setPanel(.on), "fixture re-opens the dock")
        check(engine.panelSelectedWindow() == WindowId(14), "fixture baseline: the re-opened dock holds content")
        engine.panelContentSince = CFAbsoluteTimeGetCurrent()
        engine.panelRefillDueNow()
        check(
            engine.panelContentSince == nil && engine.panelLaunchPending == false,
            "a refill firing on an occupied shown slot clears the recovery and launches nothing"
        )

        engine.panelWindowDestroyed(WindowId(14))
        let since = engine.panelContentSince ?? 0
        engine.panelRecoverySweep(now: since + Engine.panelRecoveryTimeout - 1)
        check(
            engine.panel?.open == true && engine.panelContentSince != nil,
            "the give-up sweep is a no-op before the recovery timeout"
        )
        engine.panelRecoverySweep(now: since + Engine.panelRecoveryTimeout)
        check(
            engine.panel?.open != true,
            "the give-up sweep closes the dock at the recovery timeout"
        )
        check(
            engine.panelContentSince == nil && engine.panelLaunchPending == false,
            "the give-up sweep clears the recovery and launch flags"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16),
            "the given-up dock releases the tiling area back to full width"
        )

        check(
            near(Engine.panelRefillDelay(appRunning: true), 1.5)
                && near(Engine.panelRefillDelay(appRunning: false), 5.0),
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
        let two = Self.isolatedEngine(config: twoSlot, monitors: [monitor])
        two.panel = Engine.PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
        two.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
        two.cyclePanel(1)
        check(
            two.panel?.selected == 1 && two.panelContentSince != nil && two.panelLaunchPending,
            "cycling onto a vacant slot while open starts recovery"
        )

        engine.catalog.forget(WindowId(10))
        engine.catalog.forget(WindowId(14))
        engine.catalog.register(vivaldi(WindowId(16), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(engine.setPanel(.on), "fixture re-opens the dock for the ghost sweep")
        check(engine.panelSelectedWindow() == WindowId(16), "fixture baseline: the re-opened dock holds the sweep subject")
        engine.sweepDeadPanelWindows(alive: [:])
        check(
            engine.panel?.open == true && engine.panelContentSince != nil && engine.panelSelectedWindow() == nil,
            "the ghost sweep frees a dead shown window into recovery while the dock stays open"
        )
        let resurrected = vivaldi(WindowId(17), frame: Box(x: 100, y: 100, width: 300, height: 400))
        engine.catalog.register(resurrected)
        check(engine.adoptPanel(resurrected), "a replacement docks into the swept slot")
        engine.sweepDeadPanelWindows(alive: [WindowId(17): Box(x: 0, y: 0, width: 300, height: 800)])
        check(
            engine.panelSelectedWindow() == WindowId(17),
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
        func fixture(_ display: MonitorInfo) -> (engine: Engine, deadlines: RecordingDeadlines) {
            let timed = Self.timedFixture(monitors: [display], config: config)
            timers.append(timed.deadlines)
            return (timed.engine, timed.deadlines)
        }
        func fireRefillTimers() {
            for timer in timers { timer.fireAll() }
        }

        let (engine, engineTimers) = fixture(display(921, x: 300_000))
        engine.panelRefillDelayOverride = 0
        engine.catalog.register(dockWindow(WindowId(10), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(engine.setPanel(.on), "fixture docks and opens the dock for the rebuild")
        engine.panelWindowDestroyed(WindowId(10))
        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            engine.panel?.open == true && engine.panelContentSince != nil,
            "fixture: the destroyed dock window starts recovery with its refill pending"
        )
        check(engineTimers.armedDelays.last == 0, "fixture: the refill waits the test's zero delay")
        _ = engine.updateDisplayContexts(to: [display(921, x: 300_000, width: 1200, height: 900)])
        fireRefillTimers()
        check(
            engine.panelLaunchPending,
            "a display rebuild that keeps the dock's display keeps the pending refill"
        )
        let replacement = dockWindow(WindowId(11), frame: Box(x: 100, y: 100, width: 300, height: 400))
        engine.catalog.register(replacement)
        let claimed = engine.adoptPanelWindowsIfVacant()
        check(
            claimed && engine.panel?.open == true && engine.panelSelectedWindow() == replacement.windowID,
            "the refill docks its window into the rebuilt slot"
        )

        let (spaceEngine, spaceTimers) = fixture(display(925, x: 600_000))
        spaceEngine.panelRefillDelayOverride = 0.05
        spaceEngine.activeSpaceID = 7
        spaceEngine.spaceOfDisplay = [925: 7]
        spaceEngine.commitSpaceChange(to: 8, on: 925)
        spaceEngine.catalog.register(dockWindow(WindowId(40), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(spaceEngine.setPanel(.on), "fixture docks and opens the dock in Space 8")
        spaceEngine.panelWindowDestroyed(WindowId(40))
        spaceEngine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(spaceEngine.panelContentSince != nil, "fixture: the dock starts recovery before leaving Space 8")
        check(spaceTimers.armedDelays.last == 0.05, "fixture: the refill waits the test's short delay")
        let armedBeforeAway = spaceTimers.armedDelays.count
        spaceEngine.commitSpaceChange(to: 7, on: 925)
        fireRefillTimers()
        check(
            spaceTimers.armedDelays.count == armedBeforeAway + 1 && spaceEngine.panelRefillDeadline != nil,
            "a fire while the dock's Space is away re-arms the deadline"
        )
        check(
            spaceEngine.panelContentSince != nil && !spaceEngine.panelLaunchPending
                && spaceEngine.panelLaunchAttempts == 0,
            "a fire while the dock's Space is away launches nothing"
        )
        spaceEngine.commitSpaceChange(to: 8, on: 925)
        fireRefillTimers()
        check(
            spaceEngine.panelLaunchPending && spaceEngine.panelLaunchAttempts == 1,
            "a native Space switch on the dock's display refills after returning inside the deadline"
        )
        let spaceReplacement = dockWindow(WindowId(41), frame: Box(x: 100, y: 100, width: 300, height: 400))
        spaceEngine.catalog.register(spaceReplacement)
        let spaceClaimed = spaceEngine.adoptPanelWindowsIfVacant()
        check(
            spaceClaimed && spaceEngine.panel?.open == true
                && spaceEngine.panelSelectedWindow() == spaceReplacement.windowID,
            "the refill after a Space switch docks its window"
        )

        let (awayPast, awayTimers) = fixture(display(926, x: 700_000))
        awayPast.panelRefillDelayOverride = 0.05
        awayPast.activeSpaceID = 7
        awayPast.spaceOfDisplay = [926: 7]
        awayPast.commitSpaceChange(to: 8, on: 926)
        awayPast.catalog.register(dockWindow(WindowId(45), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(awayPast.setPanel(.on), "fixture docks and opens the dock in Space 8 for the deadline case")
        awayPast.panelWindowDestroyed(WindowId(45))
        awayPast.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        awayPast.commitSpaceChange(to: 7, on: 926)
        awayPast.panelContentSince = CFAbsoluteTimeGetCurrent() - Engine.panelRecoveryTimeout - 1
        let armedBeforePast = awayTimers.armedDelays.count
        fireRefillTimers()
        check(
            awayPast.panelContentSince != nil,
            "a fire past the deadline keeps the stamp for the sweep"
        )
        check(
            awayTimers.armedDelays.count == armedBeforePast,
            "a fire past the deadline arms nothing"
        )
        check(
            awayPast.panelRefillDeadline == nil,
            "the away re-arm stops at the deadline"
        )
        awayPast.commitSpaceChange(to: 8, on: 926)
        awayPast.panelRecoverySweep(now: (awayPast.panelContentSince ?? 0) + Engine.panelRecoveryTimeout)
        check(
            awayPast.panel?.open != true && !awayPast.panelLaunchPending,
            "the sweep closes the dock that returned past the deadline"
        )

        let lost = fixture(display(922, x: 400_000)).engine
        lost.panelRefillDelayOverride = 0
        lost.catalog.register(dockWindow(WindowId(20), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        lost.panel = Engine.PanelState(windows: [0: WindowId(20)], selected: 0, open: true)
        lost.panelWindowDestroyed(WindowId(20))
        lost.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(lost.panelContentSince != nil, "fixture: the second dock starts recovery")
        _ = lost.updateDisplayContexts(to: [display(923, x: 401_000)])
        fireRefillTimers()
        check(
            !lost.panelLaunchPending,
            "a display rebuild that moves the dock to another display does not refill"
        )
        lost.panelRecoverySweep(now: (lost.panelContentSince ?? 0) + Engine.panelRecoveryTimeout)
        check(
            lost.panel?.open != true,
            "the dock whose display disappeared still gives up at the recovery timeout"
        )

        let steady = fixture(display(924, x: 500_000)).engine
        steady.panelRefillDelayOverride = 0
        steady.catalog.register(dockWindow(WindowId(30), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        steady.panel = Engine.PanelState(windows: [0: WindowId(30)], selected: 0, open: true)
        _ = steady.updateDisplayContexts(to: [display(924, x: 500_000, width: 1200, height: 900)])
        fireRefillTimers()
        check(
            steady.panel?.open == true && steady.panel?.windows[0] == WindowId(30)
                && steady.panelContentSince == nil && !steady.panelLaunchPending,
            "a display rebuild with no dock recovery pending leaves the dock untouched"
        )

        let cleared = fixture(display(927, x: 800_000)).engine
        cleared.panelRefillDelayOverride = 0
        cleared.catalog.register(dockWindow(WindowId(50), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(cleared.setPanel(.on), "fixture docks and opens the dock for the cleared-recovery case")
        cleared.panelWindowDestroyed(WindowId(50))
        cleared.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        cleared.panelContentSince = nil
        fireRefillTimers()
        check(
            !cleared.panelLaunchPending && cleared.panel?.windows[0] == nil && cleared.panelLaunchAttempts == 0,
            "a refill after the recovery was cleared launches nothing"
        )

        let twice = fixture(display(928, x: 900_000)).engine
        twice.panelRefillDelayOverride = 0
        twice.catalog.register(dockWindow(WindowId(60), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        check(twice.setPanel(.on), "fixture docks and opens the dock for the two-destroy case")
        twice.panelWindowDestroyed(WindowId(60))
        twice.catalog.register(dockWindow(WindowId(61), frame: Box(x: 660, y: 8, width: 332, height: 784)))
        twice.panel?.windows[0] = WindowId(61)
        twice.panelWindowDestroyed(WindowId(61))
        twice.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        let launchesBefore = twice.panelLaunchAttempts
        fireRefillTimers()
        check(
            twice.panelLaunchAttempts == launchesBefore + 1 && twice.panelLaunchPending,
            "two destroys arm one refill and launch once"
        )
    }

    mutating func panelRefillFiresAfterTheProductionDelay() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(925, x: 160_000)
        let timed = Self.timedFixture(monitors: [monitor], config: config)
        let engine = timed.engine
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.panelAppIsRunning = { _ in true }
        let pid: pid_t = 111
        let id: WindowId = 999_731
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        engine.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        defer {
            engine.applier.forget(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        engine.panelWindowDestroyed(id)
        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            engine.panelContentSince != nil && !engine.panelLaunchPending,
            "fixture: the destroyed shown window arms the production-delay refill"
        )
        check(
            timed.deadlines.armedDelays.last == Engine.panelRefillDelay(appRunning: true),
            "fixture: the refill waits the production delay of a running app"
        )
        timed.deadlines.fireAll()
        check(
            engine.panelLaunchPending,
            "the production refill delay reaches the launch wait when it fires"
        )
    }

    mutating func panelSweepReadsTheWindowServerThroughTheSeam() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(926, x: 170_000)
        let engine = Self.engineFixture(monitors: [monitor], config: config)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 999_800
        let id: WindowId = 999_801
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        engine.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        engine.readWindowServerFrames = { ids in
            ids.reduce(into: [WindowId: Box]()) { frames, window in
                frames[window] = record.frame
            }
        }
        defer {
            engine.readWindowServerFrames = AXKernel.windowServerFrames
            engine.applier.forget(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        engine.sweepDeadPanelWindows()
        check(
            engine.panel?.windows[0] == id && engine.catalog.records[id] != nil,
            "the dead-window sweep keeps a window the engine's window-server seam lists"
        )
        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    }

    mutating func panelSpuriousDestroyKeepsTheLiveWindow() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(960, x: 120_000)
        let timed = Self.timedFixture(monitors: [monitor], config: config)
        let engine = timed.engine
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 999_600
        let id: WindowId = 999_601
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        engine.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)

        engine.readWindowServerFrames = { ids in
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
        engine.applier.onWrite = { window, _, _ in
            lock.lock()
            defer { lock.unlock() }
            writes.append(window)
            return true
        }
        engine.applier.probeFrames = { _ in [:] }
        defer {
            engine.applier.onWrite = nil
            engine.applier.probeFrames = AXKernel.windowServerFrames
            engine.applier.forget(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        let applied = Box(x: 700, y: 8, width: 300, height: 784)
        engine.lastApplied[id] = applied
        engine.gaveUpWrites.insert(id)
        engine.panelWindowDied(id)
        check(
            engine.catalog.records[id] != nil,
            "a spurious destroy keeps the live dock window's record"
        )
        check(
            engine.panel?.windows[0] == id,
            "a spurious destroy keeps the live id in its slot"
        )
        check(
            engine.lastApplied[id] == applied,
            "a spurious destroy keeps the applied-frame memo"
        )
        check(timed.deadlines.armedDelays.isEmpty,
              "a destroy the live list overrules at once arms no grace")
        check(
            engine.gaveUpWrites.contains(id) && engine.catalog.records[id] != nil
                && engine.panel?.windows[0] == id,
            "a spurious destroy keeps the give-up with the live record and slot"
        )
        engine.togglePanelMaximize()
        let writeDeadline = Date().addingTimeInterval(2)
        while Date() < writeDeadline, written().isEmpty || engine.gaveUpWrites.contains(id) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            written().contains(id) && !engine.gaveUpWrites.contains(id),
            "a maximize write in the spurious-destroy gap reaches the kernel and reports its success"
        )

        engine.gaveUpWrites.insert(id)
        let memoBeforeGrace = engine.lastApplied[id]
        engine.readWindowServerFrames = { _ in [:] }
        engine.panelWindowDied(id)
        engine.readWindowServerFrames = { ids in
            ids.reduce(into: [WindowId: Box]()) { frames, window in
                frames[window] = record.frame
            }
        }
        check(timed.deadlines.armedDelays.last == Engine.panelDestroyGrace,
              "fixture: a destroy the live list does not overrule waits one grace")
        var probes = 0
        let liveList = engine.readWindowServerFrames
        engine.readWindowServerFrames = { ids in
            probes += 1
            return liveList(ids)
        }
        timed.deadlines.fireAll()
        check(probes == 1, "the grace asks the window server once when it fires")
        check(
            engine.catalog.records[id] != nil && engine.panel?.windows[0] == id,
            "a grace overruled by the live list keeps the record and the slot"
        )
        check(
            engine.lastApplied[id] == memoBeforeGrace && engine.gaveUpWrites.contains(id),
            "a grace overruled by the live list keeps the memo and the give-up"
        )
        check(
            engine.panelContentSince == nil,
            "a grace overruled by the live list arms no refill"
        )

        engine.readWindowServerFrames = { _ in [:] }
        engine.gaveUpWrites.insert(id)
        let armedBeforeNotice = timed.deadlines.armedDelays.count
        engine.panelWindowDied(id)
        engine.panelWindowDied(id)
        check(
            timed.deadlines.armedDelays.count == armedBeforeNotice + 1,
            "a second destroy notice for the same window arms no second grace"
        )
        timed.deadlines.fireAll()
        check(
            engine.catalog.records[id] == nil && engine.panel?.windows[0] == nil,
            "a real destroy still forgets the record and frees the slot"
        )
        check(
            engine.lastApplied[id] == nil,
            "a real destroy still drops the applied-frame memo"
        )
        check(
            !engine.gaveUpWrites.contains(id),
            "a real destroy still drops the give-up with the record"
        )

        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
    }

    mutating func panelCloseDropsThePendingRefill() {
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Vivaldi")]
        let monitor = Self.isolatedDisplay(961, x: 140_000)
        let timed = Self.timedFixture(monitors: [monitor], config: config)
        let engine = timed.engine
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in }
        let pid: pid_t = 999_700
        let id: WindowId = 999_701
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        engine.panel = Engine.PanelState(windows: [0: id], selected: 0, open: true)
        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        engine.panelRefillDelayOverride = 0
        defer {
            engine.applier.forget(pid: pid)
            AXKernel.retireLane(for: pid)
        }

        engine.panelWindowDestroyed(id)
        check(
            engine.panelContentSince != nil && engine.panelRefillDeadline != nil,
            "fixture: the destroyed shown window arms a refill deadline"
        )
        engine.setPanel(.toggle)
        check(
            engine.panel?.open != true && engine.panelContentSince == nil,
            "closing the dock clears the refill stamp the deadline waits on"
        )
        check(engine.panelRefillDeadline == nil, "closing the dock ends the refill wait")
        let attempts = engine.panelLaunchAttempts
        timed.deadlines.fireAll()
        check(
            engine.panelRefillDeadline == nil && engine.panelLaunchAttempts == attempts,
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
        let timed = Self.timedFixture(monitors: [display], config: config)
        let engine = timed.engine
        engine.panelLaunch = { _, _ in }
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
        engine.catalog.register(first)
        engine.catalog.register(second)
        check(engine.setPanel(.on), "fixture: the dock opens with a window")
        check(
            engine.panel?.windows == [0: first.windowID, 1: second.windowID],
            "fixture: both slots hold a window"
        )
        engine.panelWindowDestroyed(first.windowID)
        engine.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        engine.cyclePanel(1)
        check(engine.panelSelectedWindow() == second.windowID, "fixture: the user selects the intact slot")
        let attempts = engine.panelLaunchAttempts
        timed.deadlines.fireAll()
        check(
            engine.panelLaunchAttempts == attempts + 1,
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
        let timed = Self.timedFixture(monitors: [display], config: config)
        let engine = timed.engine
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [display.id: 7]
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
        engine.catalog.register(first)
        engine.adoptCreatedWindow(first, titleKnown: false)
        check(
            engine.regionHolds(id) && timed.deadlines.armedDelays == [Engine.panelTitleGraceSeconds],
            "fixture: the first window waits for its title on the kernel's one grace"
        )
        engine.forgetWindow(id)
        check(
            !engine.regionHolds(id) && timed.deadlines.cancelled.count == 1,
            "forgetting the window ends its wait and cancels its grace"
        )
        let second = titleless()
        engine.catalog.register(second)
        engine.adoptCreatedWindow(second, titleKnown: false)
        check(
            timed.deadlines.armedDelays.count == 2
                && timed.deadlines.armedDelays.last == Engine.panelTitleGraceSeconds,
            "fixture: a window that reuses the id arms a grace of its own"
        )
        timed.deadlines.fireOldest()
        check(
            timed.deadlines.firedOrder == [1] && engine.tiledAssignment(of: id) != nil,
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

        let churn = Self.isolatedEngine(config: config, monitors: [monitor])
        check(!churn.ensurePanelWindow(), "cold slot: an owner-name-only slot with no launch on record starts nothing")
        churn.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(
            churn.ensurePanelWindow(),
            "a second toggle inside the launch throttle is answered by the launch still starting, not re-issued"
        )

        var launchable = config
        launchable.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let reopen = Self.isolatedEngine(config: launchable, monitors: [monitor])
        reopen.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(reopen.setPanel(.on), "fixture opens the dock on a slot with a launch in flight")
        reopen.setPanel(.off)
        reopen.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(reopen.setPanel(.on), "fixture reopens the dock inside the throttle window")
        check(
            reopen.panelSelectedWindow() == nil && reopen.panelLaunchPending
                && reopen.panelContentSince != nil,
            "a reopen inside the launch throttle arms recovery instead of leaving an open empty dock"
        )
        check(
            near(reopen.tilingArea(for: monitor).width, reserved),
            "the reopened dock keeps its strip reserved while its launch is in flight"
        )

        let died = vivaldi(WindowId(40))
        reopen.catalog.register(died)
        check(reopen.adoptPanel(died), "fixture docks a window into the reopened dock")
        reopen.panelWindowDestroyed(WindowId(40))
        reopen.setPanel(.off)
        reopen.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        reopen.setPanel(.on)
        check(
            reopen.panelSelectedWindow() == nil && reopen.panelLaunchPending
                && reopen.panelContentSince != nil,
            "a reopen after the launch's window died issues a new launch and keeps the give-up clock"
        )

        let refill = Self.isolatedEngine(config: config, monitors: [monitor])
        refill.catalog.register(vivaldi(WindowId(50)))
        check(refill.setPanel(.on), "fixture docks and opens the dock")
        refill.panelWindowDestroyed(WindowId(50))
        refill.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        refill.panelRefillDueNow()
        check(
            refill.panelLaunchPending && refill.panelContentSince != nil,
            "a refill inside the launch throttle starts a launch and keeps the give-up clock"
        )
        check(
            near(refill.tilingArea(for: monitor).width, reserved),
            "the vacant dock keeps its strip reserved while the refill waits for its window"
        )

        let replacement = vivaldi(WindowId(51))
        refill.catalog.register(replacement)
        check(refill.adoptPanel(replacement), "the refill's window docks into the vacant shown slot")
        check(
            refill.panelContentSince == nil && !refill.panelLaunchPending
                && refill.panelSelectedWindow() == WindowId(51),
            "adoption resolves the recovery"
        )
        let written = refill.lastApplied[WindowId(51)]
        let dockFrame = refill.panelFrame(for: monitor)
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

        let opened = Self.isolatedEngine(config: config, monitors: [monitor])
        opened.setPanel(.on)
        check(
            opened.panel?.open != true,
            "a slot whose launch cannot refill closes the dock in the same pass"
        )
        check(
            opened.panelContentSince == nil && !opened.panelLaunchPending,
            "the early give-up clears the recovery and the launch wait"
        )
        check(
            near(opened.tilingArea(for: monitor).width, fullWidth),
            "the early give-up releases the strip without waiting for the timeout"
        )
        opened.panelRecoverySweep(now: CFAbsoluteTimeGetCurrent() + 2)
        check(
            opened.panel?.open != true && near(opened.tilingArea(for: monitor).width, fullWidth),
            "one reconcile tick later the strip is still released"
        )

        let refilled = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        refilled.catalog.register(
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
        check(refilled.setPanel(.on), "fixture docks and opens the dock")
        refilled.panelWindowDestroyed(WindowId(30))
        check(
            refilled.panel?.open == true && refilled.panelContentSince != nil,
            "fixture: the shown window died into recovery with a refill scheduled"
        )
        refilled.panelRefillDueNow()
        check(
            refilled.panel?.open != true && refilled.panelContentSince == nil
                && near(refilled.tilingArea(for: monitor).width, fullWidth),
            "a refill whose launch cannot run gives up instead of holding the strip"
        )

        var pendingConfig = config
        pendingConfig.panel.apps = [
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        ]
        let pending = Self.isolatedEngine(config: pendingConfig, monitors: [monitor])
        pending.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        check(pending.setPanel(.on), "fixture opens the dock on a slot whose launch is in flight")
        check(
            pending.panel?.open == true && pending.panelLaunchPending,
            "a pending launch keeps the dock open while its window starts"
        )
        check(
            near(pending.tilingArea(for: monitor).width, reserved),
            "a pending launch keeps the strip reserved"
        )
        let since = pending.panelContentSince ?? 0
        pending.panelRecoverySweep(now: since + Engine.panelRecoveryTimeout - 0.1)
        check(
            pending.panel?.open == true && pending.panelLaunchPending,
            "a pending launch is not given up before the recovery timeout"
        )
        pending.panelRecoverySweep(now: since + Engine.panelRecoveryTimeout)
        check(
            pending.panel?.open != true && !pending.panelLaunchPending,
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
        func dock(_ engine: Engine, _ id: Int) -> Bool {
            let record = vivaldi(id)
            engine.catalog.register(record)
            return engine.adoptPanel(record)
        }
        let refill = Engine.panelRefillDelay(appRunning: true)
        let budget = 3
        check(
            Engine.panelCloseBudget == budget && Engine.panelCloseSettle == 30,
            "the close budget is three closes and the settle window is 30 s"
        )

        var now: CFAbsoluteTime = 1000
        let loop = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let loopLaunches = PanelLaunchCounter()
        loop.panelAppIsRunning = { _ in true }
        loop.panelLaunch = { _, _ in loopLaunches.count += 1 }
        check(loop.setPanel(.on), "fixture opens a vacant dock on a launchable slot")
        check(loopLaunches.count == 1, "the vacant dock's open launches once")
        for close in 1...budget {
            check(dock(loop, 100 + close), "fixture docks the window for close \(close) of \(budget)")
            now += refill
            loop.panelWindowDestroyed(WindowId(100 + close))
            if close < budget {
                check(
                    loop.panel?.open == true && loop.panelContentSince != nil,
                    "close \(close) of \(budget) keeps the dock open with recovery in flight"
                )
                loop.panelRefillDueNow()
                check(
                    loopLaunches.count == close + 1,
                    "close \(close) of \(budget) relaunches (\(loopLaunches.count) launches)"
                )
            }
        }
        check(loop.panel?.open != true, "close \(budget) closes the dock instead of relaunching")
        check(
            loop.panelContentSince == nil && loop.panelLaunchPending == false,
            "the tripped dock arms no recovery and no launch"
        )
        check(loop.panelSelectedWindow() == nil, "the tripped dock keeps its slot vacant")
        check(
            near(loop.tilingArea(for: monitor).width, 1000 - 16),
            "the tripped dock releases the tiling area back to full width"
        )
        check(
            loopLaunches.count == budget,
            "one open plus \(budget - 1) relaunches happen before the trip (\(loopLaunches.count) launches)"
        )
        let launchesAtTrip = loopLaunches.count
        loop.panelRefillDueNow()
        check(
            loopLaunches.count == launchesAtTrip && loop.panel?.open != true,
            "a refill tick after the trip launches nothing"
        )
        loop.panelRecoverySweep(now: now + Engine.panelRecoveryTimeout)
        check(
            loopLaunches.count == launchesAtTrip && loop.panel?.open != true,
            "the give-up sweep after the trip launches nothing"
        )

        let beforeReopen = loopLaunches.count
        check(loop.setPanel(.on), "panel on after a trip reopens the dock")
        check(
            loop.panel?.open == true && loopLaunches.count == beforeReopen + 1,
            "the reopen launches exactly once (\(loopLaunches.count - beforeReopen) launches)"
        )
        check(dock(loop, 200), "the reopened dock's window docks")
        now += refill
        loop.panelWindowDestroyed(WindowId(200))
        check(
            loop.panel?.open == true && loop.panelContentSince != nil,
            "one close after a deliberate reopen keeps the dock"
        )
        loop.panelRefillDueNow()
        check(
            loopLaunches.count == beforeReopen + 2,
            "one close after a deliberate reopen relaunches (\(loopLaunches.count - beforeReopen) launches)"
        )

        var settled: CFAbsoluteTime = 2000
        let spaced = Self.engineFixture(monitors: [monitor], config: config, clock: { settled })
        let spacedLaunches = PanelLaunchCounter()
        spaced.panelAppIsRunning = { _ in true }
        spaced.panelLaunch = { _, _ in spacedLaunches.count += 1 }
        check(spaced.setPanel(.on), "fixture opens the dock for the spaced closes")
        for close in 1...budget {
            check(dock(spaced, 300 + close), "fixture docks the spaced window for close \(close)")
            settled += Engine.panelCloseSettle
            spaced.panelWindowDestroyed(WindowId(300 + close))
            check(spaced.panel?.open == true, "a close after the settle interval keeps the dock open")
            spaced.panelRefillDueNow()
            check(
                spacedLaunches.count == close + 1,
                "a close after the settle interval relaunches (\(spacedLaunches.count) launches)"
            )
        }

        var single: CFAbsoluteTime = 3000
        let once = Self.engineFixture(monitors: [monitor], config: config, clock: { single })
        let onceLaunches = PanelLaunchCounter()
        var appRunning = true
        once.panelAppIsRunning = { _ in appRunning }
        once.panelLaunch = { _, _ in onceLaunches.count += 1 }
        check(once.setPanel(.on), "fixture opens the dock for the single close")
        check(dock(once, 400), "fixture docks the single-close window")
        single += refill
        once.panelWindowDestroyed(WindowId(400))
        check(
            once.panel?.open == true && once.panelContentSince != nil,
            "a single close keeps today's recovery"
        )
        once.panelRefillDueNow()
        check(onceLaunches.count == 2, "a single close still relaunches as today (\(onceLaunches.count) launches)")
        check(dock(once, 401), "the relaunched window docks")
        single += refill
        once.panelWindowDestroyed(WindowId(401))
        once.panelRefillDueNow()
        check(onceLaunches.count == 3, "the second close relaunches (\(onceLaunches.count) launches)")
        check(dock(once, 402), "the third window docks")
        appRunning = false
        single += Engine.panelRefillDelay(appRunning: false)
        once.panelWindowDestroyed(WindowId(402))
        check(
            once.panel?.open == true && once.panelContentSince != nil,
            "an app relaunch keeps the dock recovery"
        )
        once.panelRefillDueNow()
        check(onceLaunches.count == 4, "an app relaunch relaunches (\(onceLaunches.count) launches)")
        appRunning = true
        check(dock(once, 403), "the app's restored window docks")
        single += refill
        once.panelWindowDestroyed(WindowId(403))
        check(
            once.panel?.open == true && once.panelContentSince != nil,
            "the first close after an app relaunch keeps the dock"
        )
        once.panelRefillDueNow()
        check(
            onceLaunches.count == 5,
            "the app relaunch reset the budget, so one more close relaunches (\(onceLaunches.count) launches)"
        )

        var shortNow: CFAbsoluteTime = 4000
        let short = Self.engineFixture(monitors: [monitor], config: config, clock: { shortNow })
        let shortLaunches = PanelLaunchCounter()
        short.panelAppIsRunning = { _ in true }
        short.panelLaunch = { _, _ in shortLaunches.count += 1 }
        check(short.setPanel(.on), "fixture opens the dock for the short-lived windows")
        for close in 1...budget {
            check(Self.dockBudgetWindow(short, 900 + close), "fixture docks short-lived window \(close)")
            shortNow += 10
            short.panelWindowDestroyed(WindowId(900 + close))
            if close < budget {
                check(
                    short.panel?.open == true && short.panelContentSince != nil,
                    "short-lived close \(close) keeps the dock open"
                )
                short.panelRefillDueNow()
                check(
                    shortLaunches.count == close + 1,
                    "short-lived close \(close) relaunches (\(shortLaunches.count) launches)"
                )
            }
        }
        check(
            short.panel?.open != true,
            "three closes of windows that lived 10 s each trip the budget"
        )
        let shortLaunchesAtTrip = shortLaunches.count
        short.panelRefillDueNow()
        short.panelRecoverySweep(now: shortNow + Engine.panelRecoveryTimeout)
        check(
            shortLaunches.count == shortLaunchesAtTrip && short.panel?.open != true,
            "no relaunch after the short-lived closes trip the budget"
        )
    }

    mutating func panelCloseBudgetIgnoresExpectedLossesAndQuits() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)

        var now: CFAbsoluteTime = 1000
        let expected = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let expectedLaunches = PanelLaunchCounter()
        expected.panelAppIsRunning = { _ in true }
        expected.panelLaunch = { _, _ in expectedLaunches.count += 1 }
        check(expected.setPanel(.on), "fixture opens the dock for the expected losses")
        for loss in 1...3 {
            check(Self.dockBudgetWindow(expected, 500 + loss), "fixture docks the window for expected loss \(loss)")
            now += refill
            expected.panelLoss[WindowId(500 + loss)] = .expected
            expected.panelWindowDestroyed(WindowId(500 + loss))
            check(
                expected.panelLoss[WindowId(500 + loss)] == nil,
                "expected loss \(loss) consumes the mark"
            )
            check(
                expected.panel?.open == true && expected.panelContentSince != nil,
                "expected loss \(loss) keeps the dock open with recovery in flight"
            )
            expected.panelRefillDueNow()
            check(
                expectedLaunches.count == loss + 1,
                "expected loss \(loss) relaunches (\(expectedLaunches.count) launches)"
            )
        }
        check(
            expected.panel?.open == true && expectedLaunches.count == 4,
            "three expected losses never trip the close budget"
        )

        var quitNow: CFAbsoluteTime = 2000
        let quit = Self.engineFixture(monitors: [monitor], config: config, clock: { quitNow })
        let quitLaunches = PanelLaunchCounter()
        var appRunning = true
        quit.panelAppIsRunning = { _ in appRunning }
        quit.panelLaunch = { _, _ in quitLaunches.count += 1 }
        check(quit.setPanel(.on), "fixture opens the dock for the quit cycles")
        for cycle in 1...3 {
            check(Self.dockBudgetWindow(quit, 600 + cycle), "fixture docks the window for quit cycle \(cycle)")
            quitNow += refill
            appRunning = true
            quit.panelWindowDestroyed(WindowId(600 + cycle))
            appRunning = false
            check(quit.panel?.open == true, "quit cycle \(cycle) keeps the dock open")
            quit.panelRefillDueNow()
            check(
                quitLaunches.count == cycle + 1,
                "quit cycle \(cycle) relaunches (\(quitLaunches.count) launches)"
            )
            appRunning = true
        }
        check(
            quit.panel?.open == true && quitLaunches.count == 4,
            "three quit cycles reopen the dock every time"
        )
    }

    mutating func panelCloseBudgetResetsOnEveryOpen() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)

        var now: CFAbsoluteTime = 1000
        let reopen = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let reopenLaunches = PanelLaunchCounter()
        reopen.panelAppIsRunning = { _ in true }
        reopen.panelLaunch = { _, _ in reopenLaunches.count += 1 }
        check(reopen.setPanel(.on), "fixture opens the dock for the panel on reset")
        for close in 1...2 {
            check(Self.dockBudgetWindow(reopen, 700 + close), "fixture docks window \(close) for the panel on reset")
            now += refill
            reopen.panelWindowDestroyed(WindowId(700 + close))
            check(reopen.panel?.open == true, "close \(close) keeps the dock open")
            reopen.panelRefillDueNow()
            check(reopenLaunches.count == close + 1, "close \(close) relaunches (\(reopenLaunches.count) launches)")
        }
        check(Self.dockBudgetWindow(reopen, 703), "the third window docks before panel on")
        let beforeOn = reopenLaunches.count
        check(reopen.setPanel(.on), "panel on while open is accepted")
        check(reopen.panel?.open == true, "panel on while open keeps the dock open")
        now += refill
        reopen.panelWindowDestroyed(WindowId(703))
        check(
            reopen.panel?.open == true && reopen.panelContentSince != nil,
            "one close after panel on while open keeps the dock"
        )
        reopen.panelRefillDueNow()
        check(
            reopenLaunches.count == beforeOn + 1,
            "panel on while open reset the budget, so the close relaunches (\(reopenLaunches.count) launches)"
        )

        var tripNow: CFAbsoluteTime = 2000
        let adopted = Self.engineFixture(monitors: [monitor], config: config, clock: { tripNow })
        let adoptedLaunches = PanelLaunchCounter()
        adopted.panelAppIsRunning = { _ in true }
        adopted.panelLaunch = { _, _ in adoptedLaunches.count += 1 }
        check(adopted.setPanel(.on), "fixture opens the dock for the adoption reopen")
        for close in 1...3 {
            check(Self.dockBudgetWindow(adopted, 800 + close), "fixture docks window \(close) for the adoption trip")
            tripNow += refill
            adopted.panelWindowDestroyed(WindowId(800 + close))
            if close < 3 {
                adopted.panelRefillDueNow()
            }
        }
        check(adopted.panel?.open != true, "three closes trip the dock before the adoption")
        check(Self.dockBudgetWindow(adopted, 803), "an at-dock window is adopted after the trip")
        check(adopted.panel?.open == true, "the adoption reopens the dock")
        let beforeClose = adoptedLaunches.count
        tripNow += refill
        adopted.panelWindowDestroyed(WindowId(803))
        check(
            adopted.panel?.open == true && adopted.panelContentSince != nil,
            "one close after the adoption reopen keeps the dock"
        )
        adopted.panelRefillDueNow()
        check(
            adoptedLaunches.count == beforeClose + 1,
            "the adoption reopen reset the budget, so one close relaunches (\(adoptedLaunches.count) launches)"
        )
    }

    mutating func panelCloseBudgetIgnoresConfirmedEngineLosses() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)

        var rebuildNow: CFAbsoluteTime = 1000
        let rebuild = Self.engineFixture(monitors: [monitor], config: config, clock: { rebuildNow })
        let rebuildLaunches = PanelLaunchCounter()
        rebuild.panelAppIsRunning = { _ in true }
        rebuild.panelLaunch = { _, _ in rebuildLaunches.count += 1 }
        check(rebuild.setPanel(.on), "fixture opens the dock for the engine losses")
        for loss in 1...3 {
            check(Self.dockBudgetWindow(rebuild, 500 + loss), "fixture docks window \(loss) for the engine loss")
            rebuildNow += refill
            _ = rebuild.updateDisplayContexts(to: [monitor])
            rebuild.sweepDeadPanelWindows(alive: [:])
            check(
                rebuild.panel?.open == true && (rebuild.panelCloseStreak[0]?.closes ?? 0) == 0,
                "engine loss \(loss) keeps the dock open with no close counted"
            )
            rebuild.panelLastLaunchAt[0] = nil
            rebuild.panelRefillDueNow()
            check(
                rebuildLaunches.count == loss + 1,
                "engine loss \(loss) relaunches (\(rebuildLaunches.count) launches)"
            )
            rebuild.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        }
        check(
            rebuild.panel?.open == true && rebuildLaunches.count == 4,
            "three engine losses never trip the close budget"
        )

        var userNow: CFAbsoluteTime = 2000
        let user = Self.engineFixture(monitors: [monitor], config: config, clock: { userNow })
        let userLaunches = PanelLaunchCounter()
        user.panelAppIsRunning = { _ in true }
        user.panelLaunch = { _, _ in userLaunches.count += 1 }
        check(user.setPanel(.on), "fixture opens the dock for the user close after a loss")
        check(Self.dockBudgetWindow(user, 600), "fixture docks the window for the user close")
        userNow += refill
        _ = user.updateDisplayContexts(to: [monitor])
        user.sweepDeadPanelWindows(alive: [:])
        check(
            user.panel?.open == true && (user.panelCloseStreak[0]?.closes ?? 0) == 0,
            "one engine loss counts no close before the user close"
        )
        user.panelLastLaunchAt[0] = nil
        user.panelRefillDueNow()
        check(Self.dockBudgetWindow(user, 601), "the replacement window docks after the engine loss")
        userNow += refill
        user.panelWindowDestroyed(WindowId(601))
        check(
            user.panel?.open == true && (user.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user destroy after an engine loss counts as the first close"
        )
        user.panelRefillDueNow()
        check(userLaunches.count == 3, "the first user close relaunches (\(userLaunches.count) launches)")
    }

    mutating func panelCloseBudgetResetsOnASpaceRestore() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the Space restore")
        for close in 1...3 {
            check(Self.dockBudgetWindow(engine, 700 + close), "fixture docks window \(close) before the Space restore")
            now += refill
            engine.panelWindowDestroyed(WindowId(700 + close))
            if close < 3 {
                engine.panelRefillDueNow()
            }
        }
        check(engine.panel?.open != true, "three closes trip the dock before the Space restore")

        let restored = WindowId(704)
        engine.catalog.register(Self.budgetWindow(704))
        let box = Engine.SpaceContextBox(
            workspaces: engine.store.snapshotContext(for: monitor.id),
            monitorFrame: monitor.frame,
            focusedWindowID: nil,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: PanelController.contextState(
                panel: Engine.PanelState(windows: [0: restored], selected: 0, open: true), width: nil, maximized: false),
            ownedWindows: []
        )
        engine.installSpaceContext(box, for: monitor.id)
        check(
            engine.panel?.open == true && engine.panel?.windows[0] == restored,
            "the Space restore opens the dock with its window"
        )
        now += refill
        engine.panelWindowDestroyed(restored)
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
            "one close after the Space restore keeps the dock open at close 1"
        )
        engine.panelRefillDueNow()
        check(launches.count == 4, "the first close after the Space restore relaunches (\(launches.count) launches)")

        check(Self.dockBudgetWindow(engine, 705), "the second window docks after the Space restore")
        now += refill
        engine.panelWindowDestroyed(WindowId(705))
        check(engine.panel?.open == true, "the second close after the Space restore keeps the dock open")
        engine.panelRefillDueNow()
        check(Self.dockBudgetWindow(engine, 706), "the third window docks after the Space restore")
        now += refill
        engine.panelWindowDestroyed(WindowId(706))
        check(engine.panel?.open != true, "three closes after the Space restore trip the dock")
    }

    mutating func panelCloseBudgetDropsAMarkWhenTheSlotTakesTheRecordAgain() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the surviving record")
        let id = WindowId(900)
        check(Self.dockBudgetWindow(engine, 900), "the dock keeps the window the rebuild will mark")
        _ = engine.updateDisplayContexts(to: [monitor])
        check(engine.panelLoss[id] != nil, "the rebuild marks the surviving window")
        engine.panel?.windows[0] = nil
        check(Self.dockBudgetWindow(engine, 900), "the surviving window's slot takes its record again")
        now += refill
        engine.panelWindowDestroyed(id)
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user close after the record is taken again counts 1"
        )
    }

    mutating func panelCloseBudgetDropsAMarkWhenTheSweepSeesTheWindowAlive() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the sweep liveness")
        let id = WindowId(910)
        check(Self.dockBudgetWindow(engine, 910), "the dock keeps the window the sweep will find alive")
        _ = engine.updateDisplayContexts(to: [monitor])
        check(engine.panelLoss[id] != nil, "the rebuild marks the window before the sweep")
        let living: [WindowId: Box] = [id: Box(x: 660, y: 8, width: 332, height: 784)]
        engine.sweepDeadPanelWindows(alive: living)
        check(engine.panelLoss[id] != nil, "the first living sighting keeps the mark")
        engine.sweepDeadPanelWindows(alive: living)
        check(engine.panelLoss[id] == nil, "the second living sighting drops the mark")
        now += refill
        engine.panelWindowDestroyed(id)
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a user close after the sweep liveness counts 1"
        )
    }

    mutating func panelCloseBudgetWaitsForASecondSweepSighting() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the animation race")
        let id = WindowId(930)
        check(Self.dockBudgetWindow(engine, 930), "the dock keeps the window the sweep will list once")
        _ = engine.updateDisplayContexts(to: [monitor])
        check(engine.panelLoss[id] != nil, "the rebuild marks the window before the race")
        engine.sweepDeadPanelWindows(alive: [id: Box(x: 660, y: 8, width: 332, height: 784)])
        check(engine.panelLoss[id] != nil, "one living sighting keeps the mark")
        engine.sweepDeadPanelWindows(alive: [:])
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 0,
            "the confirmation after one living sighting is not a user close"
        )
    }

    mutating func panelCloseBudgetSpaceRestoreDropsAMark() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the Space restore")
        let id = WindowId(940)
        check(Self.dockBudgetWindow(engine, 940), "the dock keeps the window the rebuild will mark")
        _ = engine.updateDisplayContexts(to: [monitor])
        check(engine.panelLoss[id] != nil, "the rebuild marks the window before the restore")
        engine.panel?.windows[0] = nil
        engine.catalog.register(Self.budgetWindow(940))
        let box = Engine.SpaceContextBox(
            workspaces: engine.store.snapshotContext(for: monitor.id),
            monitorFrame: monitor.frame,
            focusedWindowID: nil,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: PanelController.contextState(
                panel: Engine.PanelState(windows: [0: id], selected: 0, open: true), width: nil, maximized: false),
            ownedWindows: []
        )
        engine.installSpaceContext(box, for: monitor.id)
        check(
            engine.panel?.windows[0] == id,
            "the Space restore reinstates the recycled id"
        )
        now += refill
        engine.panelWindowDestroyed(id)
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
            "a close of the restored window counts 1"
        )
    }

    mutating func panelCloseBudgetResetsWhenTheAppQuitsBeforeTheDestroy() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock before the quit")
        for close in 1...2 {
            check(Self.dockBudgetWindow(engine, 500 + close), "the dock takes window \(close) before the quit")
            now += refill
            engine.panelWindowDestroyed(WindowId(500 + close))
            check(
                engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == close,
                "close \(close) before the quit counts"
            )
            engine.panelRefillDueNow()
        }
        check(Self.dockBudgetWindow(engine, 503), "the dock takes the window the quit catches")
        engine.panelAppIsRunning = { _ in false }
        now += refill
        engine.panelWindowDestroyed(WindowId(503))
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 0,
            "a quit before the destroy starts a fresh budget"
        )
        engine.panelAppIsRunning = { _ in true }
        engine.panelLastLaunchAt[0] = nil
        engine.panelRefillDueNow()
        check(Self.dockBudgetWindow(engine, 504), "the replacement window docks after the quit")
        now += refill
        engine.panelWindowDestroyed(WindowId(504))
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
            "the next user close after the quit counts 1"
        )
    }

    mutating func panelCloseBudgetClearsMarksWhenTheDockTrips() {
        let monitor = Self.budgetMonitor()
        var config = Self.budgetConfig()
        config.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        )
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the two-slot dock for the trip")
        check(Self.dockBudgetWindow(engine, 800), "the first slot takes a window before the trip")
        check(Self.dockBudgetWindow(engine, 801), "the second slot keeps a survivor across the trip")
        _ = engine.updateDisplayContexts(to: [monitor])
        check(
            engine.panelLoss[WindowId(800)] != nil
                && engine.panelLoss[WindowId(801)] != nil,
            "the rebuild marks both dock windows"
        )
        now += refill
        engine.panelWindowDestroyed(WindowId(800))
        engine.panelRefillDueNow()
        for close in 1...3 {
            check(Self.dockBudgetWindow(engine, 801 + close), "the trip's close \(close) docks a window")
            now += refill
            engine.panelWindowDestroyed(WindowId(801 + close))
            if close < 3 { engine.panelRefillDueNow() }
        }
        check(engine.panel?.open != true, "three closes trip the dock")
        check(engine.panel?.windows[1] == WindowId(801), "the survivor stays in the second slot")
        engine.cyclePanel(1)
        check(engine.setPanel(.on), "the second slot reopens the dock")
        now += refill
        engine.panelWindowDestroyed(WindowId(801))
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[1]?.closes ?? 0) == 1,
            "the survivor's first close after the trip counts 1"
        )
    }

    mutating func panelCloseBudgetSweepClearsWhenTheAppIsGone() {
        let monitor = Self.budgetMonitor()
        let config = Self.budgetConfig()
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the dock for the sweep-only reset")
        check(Self.dockBudgetWindow(engine, 950), "the first window docks before the quit")
        now += refill
        engine.panelWindowDestroyed(WindowId(950))
        engine.panelRefillDueNow()
        check(Self.dockBudgetWindow(engine, 951), "the second window docks before the monitor goes away")
        engine.store.replaceMonitorsPreservingContexts([])
        now += refill
        engine.panelWindowDestroyed(WindowId(951))
        check(
            (engine.panelCloseStreak[0]?.closes ?? 0) == 2,
            "the destroy without a monitor counts the second close"
        )
        engine.panelAppIsRunning = { _ in false }
        now += Engine.panelRecoveryTimeout
        engine.panelRecoverySweep(now: now)
        check(
            (engine.panelCloseStreak[0]?.closes ?? 0) == 0,
            "the sweep clears the streak when the app is gone"
        )
    }

    mutating func panelCloseBudgetResetsOnASlotSwitch() {
        let monitor = Self.budgetMonitor()
        var config = Self.budgetConfig()
        config.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "Vivaldi", titleContains: "", launchArgument: ""
            )
        )
        let refill = Engine.panelRefillDelay(appRunning: true)
        var now: CFAbsoluteTime = 1000
        let engine = Self.engineFixture(monitors: [monitor], config: config, clock: { now })
        let launches = PanelLaunchCounter()
        engine.panelAppIsRunning = { _ in true }
        engine.panelLaunch = { _, _ in launches.count += 1 }
        check(engine.setPanel(.on), "fixture opens the two-slot dock for the cycle")
        check(Self.dockBudgetWindow(engine, 700), "the first slot takes a window before the cycle")
        check(Self.dockBudgetWindow(engine, 701), "the second slot takes a window before the cycle")
        now += refill
        engine.panelWindowDestroyed(WindowId(700))
        engine.panelRefillDueNow()
        check(Self.dockBudgetWindow(engine, 702), "the first close docks a replacement")
        now += refill
        engine.panelWindowDestroyed(WindowId(702))
        engine.panelRefillDueNow()
        check(Self.dockBudgetWindow(engine, 703), "the second close docks a replacement")
        check(
            (engine.panelCloseStreak[0]?.closes ?? 0) == 2,
            "two closes accumulate before the cycle"
        )
        engine.cyclePanel(1)
        engine.cyclePanel(1)
        check(engine.panel?.selected == 0, "two cycle steps return to the first slot")
        now += refill
        engine.panelWindowDestroyed(WindowId(703))
        check(
            engine.panel?.open == true && (engine.panelCloseStreak[0]?.closes ?? 0) == 1,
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(docked)
        engine.catalog.register(parked)

        check(engine.setPanel(.on), "setPanel(on) adopts and opens the dock")
        check(
            engine.panelSelectedWindow() == WindowId(11) && engine.panel?.open == true,
            "setPanel(on) docks the parked candidate OPEN"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "setPanel(on) reserves the dock strip"
        )
        let dockFrame = engine.lastApplied[WindowId(11)]
        let expected = engine.panelFrame(for: monitor)
        check(
            dockFrame != nil && near(dockFrame!.x, expected.x) && near(dockFrame!.width, expected.width),
            "setPanel(on) writes the dock frame"
        )

        check(engine.setPanel(.off), "setPanel(off) closes the dock")
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16),
            "setPanel(off) releases the reservation"
        )

        let disabled = Config()
        let disabledEngine = Self.isolatedEngine(config: disabled, monitors: [monitor])
        check(!disabledEngine.panelEnabled, "empty panel config disables the dock")
        check(!disabledEngine.setPanel(.toggle), "setPanel on a disabled dock fails")
        check(!disabledEngine.adoptPanelWindowsIfVacant(), "disabled dock adopts nothing")
    }

    mutating func panelBackgroundClaimRules() {
        let dock = Box(x: 700, y: 8, width: 292, height: 784)
        check(
            Engine.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 784), dock: dock),
            "dock frame: an exact match sits at the dock"
        )
        check(
            Engine.frameSitsAtDock(frame: Box(x: 600, y: 8, width: 392, height: 784), dock: dock),
            "dock frame: a different width still sits at the dock (right-anchored)"
        )
        check(
            !Engine.frameSitsAtDock(frame: Box(x: 100, y: 8, width: 292, height: 784), dock: dock),
            "dock frame: a mid-screen window does not"
        )
        check(
            !Engine.frameSitsAtDock(frame: Box(x: 700, y: 8, width: 292, height: 200), dock: dock),
            "dock frame: a short strip over the dock is not dock content"
        )

        check(
            Engine.panelBackgroundClaim(parked: true, atDock: false, titleMarked: false, launchPending: false),
            "claim: parked windows (the hidden dock) are dock content"
        )
        check(
            Engine.panelBackgroundClaim(parked: false, atDock: true, titleMarked: false, launchPending: false),
            "claim: a window at the dock frame re-opens the dock"
        )
        check(
            Engine.panelBackgroundClaim(parked: false, atDock: false, titleMarked: true, launchPending: false),
            "claim: title-marked windows are dock content by definition"
        )
        check(
            Engine.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: true),
            "claim: the panel's own pending launch may dock"
        )
        check(
            !Engine.panelBackgroundClaim(parked: false, atDock: false, titleMarked: false, launchPending: false),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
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
            !engine.adoptPanelWindowsIfVacant(),
            "background sweep does not claim a mid-screen window of the app"
        )
        check(engine.panel == nil, "no dock was built from the user's window")
        check(
            engine.adoptPanelWindowsIfVacant(explicit: true),
            "the explicit panel-on flow may still adopt it"
        )
        check(engine.panelSelectedWindow() == WindowId(7), "explicit adoption docks the window")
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for (id, owner) in [(WindowId(1), "kitty"), (WindowId(2), "Vivaldi")] {
            engine.catalog.register(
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
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: engine.modelPolicy())
        Model.insert(&workspace.state, WindowId(2), nil, policy: engine.modelPolicy())
        check(workspace.state.columns.count == 2, "fixture starts with two tiled columns")

        check(!engine.adoptPanelWindowsIfVacant(), "an all-assigned matching app adopts nothing")
        check(engine.panel == nil, "no dock without an unassigned candidate")
        check(
            workspace.state.columns.flatMap { $0 }.contains(WindowId(2)),
            "the assigned Vivaldi window keeps its column"
        )
        check(engine.panelSelectedWindow() == nil, "no window is docked while only assigned candidates exist")

        engine.catalog.register(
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
        check(engine.adoptPanelWindowsIfVacant(), "the dedicated unassigned window docks")
        check(engine.panelSelectedWindow() == WindowId(3), "the dedicated window is the dock")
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

        let recovery = Self.engineFixture(monitors: [monitor], config: config)
        let docked = window(WindowId(10), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
        recovery.catalog.register(docked)
        recovery.panel = Engine.PanelState(windows: [0: docked.windowID], selected: 0, open: true)
        recovery.panelWindowDestroyed(docked.windowID)
        check(
            recovery.panel?.open == true && recovery.panelContentSince != nil,
            "fixture: the shown dock window died into recovery"
        )
        let overlayOwned = window(WindowId(11), owner: "Vivaldi", frame: Box(x: 340, y: 300, width: 320, height: 200))
        recovery.catalog.register(overlayOwned)
        recovery.catalog.claimFloating(overlayOwned.windowID, owner: "overlay")
        check(
            overlayOwned.isTiled,
            "fixture: the pinned claim still reads tiling-tiled until the overlay floats it"
        )
        recovery.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        recovery.panelRefillDueNow()
        check(recovery.panelLaunchPending, "fixture: the recovery refill is waiting on a launch")
        check(
            !recovery.adoptPanelWindowsIfVacant(),
            "panel recovery does not dock the window the caps overlay pinned"
        )
        check(
            recovery.panelSelectedWindow() == nil && recovery.panel?.windows[0] == nil,
            "the recovered slot stays vacant for its launch"
        )
        check(
            recovery.panelContentSince != nil,
            "the vacant shown slot keeps its recovery and the give-up deadline"
        )
        recovery.detachOwnedWindow(overlayOwned)
        check(
            overlayOwned.tilingMode == .userFloating && !recovery.isPanelWindow(overlayOwned.windowID),
            "the caps summon owns the window, the dock never does"
        )

        var twoSlots = config
        twoSlots.panel.apps.append(
            Config.PanelAppConfig(
                bundleIdentifier: "net.kovidgoyal.kitty", ownerName: "kitty", titleContains: "", launchArgument: ""
            )
        )
        let switcher = Self.engineFixture(monitors: [monitor], config: twoSlots)
        let shown = window(WindowId(20), owner: "Vivaldi", frame: Box(x: 660, y: 8, width: 332, height: 784))
        switcher.catalog.register(shown)
        switcher.panel = Engine.PanelState(windows: [0: shown.windowID], selected: 0, open: true)
        let fresh = window(WindowId(21), owner: "kitty", frame: Box(x: 120, y: 140, width: 320, height: 400))
        switcher.catalog.register(fresh)
        check(
            switcher.canAdoptPanel(fresh) && !switcher.panelClaimEligible(fresh),
            "fixture: the fresh window passes explicit adoption and no background claim"
        )
        switcher.panelLastLaunchAt[1] = CFAbsoluteTimeGetCurrent() + 3600
        switcher.cyclePanel(1)
        check(switcher.panel?.selected == 1, "the switch still selects the requested slot")
        check(
            switcher.panel?.windows[1] == nil && !switcher.isPanelWindow(fresh.windowID),
            "a vacant-slot switch does not dock the user's fresh window"
        )
        check(
            fresh.isTiled && switcher.tiledAssignment(of: fresh.windowID) == nil,
            "the fresh window keeps its tiling disposition and stays unassigned"
        )
        check(
            switcher.panelContentSince != nil && switcher.panelLaunchPending,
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(record)
        check(engine.adoptPanelWindowsIfVacant(), "fixture docks")
        check(
            near(engine.panelWidth(for: monitor), 250),
            "default width comes from the fraction before any resize"
        )

        record.frame = Box(x: 592, y: 8, width: 400, height: 784)
        engine.applyPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 400),
            "a user resize becomes the saved dock width"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 400 - 8),
            "the reservation follows the resized width"
        )
        let docked = engine.lastApplied[WindowId(10)]
        check(
            docked != nil && near(docked!.width, 400) && near(docked!.x, 1000 - 8 - 400),
            "the dock re-glues to the right edge at the resized width"
        )

        record.frame = Box(x: 900, y: 8, width: 50, height: 784)
        engine.applyPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 160),
            "a too-narrow resize clamps to the minimum"
        )

        let snapshot = engine.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 160),
            "the resized width is carried in the snapshot"
        )
        check(StatePersistence.isValid(snapshot), "snapshot with a panel width stays valid")
        let successor = Self.isolatedEngine(config: config, monitors: [monitor])
        _ = successor.restore(from: snapshot)
        check(
            near(successor.panelWidth(for: monitor), 160),
            "the resized width survives the restore"
        )

        let before = engine.panelWidth(for: monitor)
        record.frame = Box(x: 832, y: 30, width: 160, height: 700)
        engine.applyPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), before),
            "a width-unchanged gesture does not touch the saved width"
        )
        check(
            near(engine.lastApplied[WindowId(10)]?.height ?? 0, 784),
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

        let engine = Self.isolatedEngine(config: config, monitors: [wide])
        let record = dockWindow(frame: Box(x: 3440 - 8 - 300, y: 8, width: 300, height: 1424))
        engine.catalog.register(record)
        check(engine.setPanel(.on), "fixture docks on the wide work area")
        record.frame = Box(x: 3440 - 8 - 2064, y: 8, width: 2064, height: 1424)
        engine.applyPanelUserResize(record.windowID)
        check(
            near(engine.panelWidth(for: wide), 2064),
            "the drag band allows a 2064pt dock on the wide work area"
        )
        let snapshot = engine.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 2064) && StatePersistence.isValid(snapshot),
            "state.json carries the width the user dragged"
        )

        let scaledEngine = Self.isolatedEngine(config: config, monitors: [scaled])
        _ = scaledEngine.restore(from: snapshot)
        let restored = dockWindow(frame: Box(x: 0, y: 0, width: 300, height: 300))
        scaledEngine.catalog.register(restored)
        check(scaledEngine.setPanel(.on), "fixture re-opens the dock on the scaled work area")
        check(
            scaledEngine.panelSelectedWindow() == restored.windowID,
            "fixture: the shown slot holds the restored dock window"
        )

        let workWidth = scaled.workArea.width
        let fitted = Engine.clampedPanelWidth(2064, workAreaWidth: workWidth)
        let dock = scaledEngine.lastApplied[restored.windowID]
        let area = scaledEngine.tilingArea(for: scaled)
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

        let wideAgain = Self.isolatedEngine(config: config, monitors: [wide])
        _ = wideAgain.restore(from: snapshot)
        check(
            near(wideAgain.panelWidth(for: wide), 2064),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(10), pid: 111, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: 1400, y: 8, width: 500, height: 1064)
        )
        engine.catalog.register(record)
        check(engine.setPanel(.on), "fixture docks the configured-width window")

        let workWidth = monitor.workArea.width
        let dock = engine.lastApplied[record.windowID]
        let area = engine.tilingArea(for: monitor)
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 5
        engine.spaceOfDisplay = [monitor.id: 5]
        let record = Self.isolatedRecord(52, on: monitor, space: 5)
        record.title = "overflow-panel"
        record.offScreen = false
        engine.catalog.register(record)
        engine.panel = Engine.PanelState(windows: [0: 52], selected: 0, open: false)
        engine.snapPanelBackToDock()
        guard let parked = engine.lastApplied[52] else {
            check(false, "fixture parks the docked window")
            return
        }

        engine.suspendedDisplays = [monitor.id]
        check(
            engine.setPanel(.on) && engine.panel?.open == true,
            "panel on during suspension still changes the dock model"
        )
        check(engine.lastApplied[52] == parked, "a suspended open publishes no dock frame")

        engine.readSpaceSnapshot = { _ in
            .init(
                displays: [monitor.id: .init(id: 5, isUserSpace: true)],
                focusedSpace: 5,
                separateSpaces: true
            )
        }
        engine.sessionSpaceDidChange()
        check(
            !engine.suspendedDisplays.contains(monitor.id),
            "the confirmed topology lifts the suspension"
        )
        check(
            engine.lastApplied[52] == engine.panelShownFrame(for: monitor),
            "the resume path docks the window of a dock opened while suspended"
        )

        engine.suspendedDisplays = [monitor.id]
        engine.lastApplied[52] = parked
        engine.suspendedDisplays = []
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[52] == engine.panelShownFrame(for: monitor),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(record)
        check(engine.adoptPanelWindowsIfVacant(), "fixture docks")
        check(
            near(engine.lastApplied[WindowId(10)]?.width ?? 0, 250),
            "fixture baseline: the dock write landed at the fraction width"
        )

        engine.changes.beginResize(WindowId(10))
        record.frame = Box(x: 642, y: 8, width: 350, height: 784)
        engine.previewPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 350),
            "a live tick drives the reservation with the observed width"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 350 - 8),
            "the tiling reflows under the hand in real time"
        )
        check(
            near(engine.lastApplied[WindowId(10)]?.width ?? 0, 250),
            "the docked window itself is never written during the gesture"
        )

        record.frame = Box(x: 692, y: 8, width: 300, height: 784)
        engine.previewPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 300),
            "each live tick re-derives from the current observed width"
        )

        record.frame = Box(x: 692, y: 30, width: 300, height: 700)
        engine.previewPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 300),
            "a width-unchanged tick keeps the reservation"
        )

        engine.changes.cancelContext(on: monitor.id)
        record.frame = Box(x: 592, y: 8, width: 400, height: 784)
        engine.applyPanelUserResize(WindowId(10))
        check(
            near(engine.panelWidth(for: monitor), 400),
            "the release saves the final observed width"
        )
        check(
            near(engine.lastApplied[WindowId(10)]?.width ?? 0, 400)
                && near(engine.lastApplied[WindowId(10)]?.x ?? 0, 592),
            "the release re-glues the docked window at the final width"
        )
        let snapshot = engine.snapshotForPersistence()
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(tiled)
        engine.catalog.register(docked)
        check(engine.adoptPanelWindowsIfVacant(), "fixture docks")
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: LayoutPolicy(visibleColumns: 2))
        engine.relayout(monitor: monitor, animated: false)
        check(
            near(engine.panelWidth(for: monitor), 250)
                && near(engine.tilingArea(for: monitor).width, 726),
            "fixture baseline: fraction dock reserves a quarter, one column fills the rest"
        )

        tiled.frame = Box(x: 8, y: 8, width: 776, height: 784)
        engine.applyUserResize(id: WindowId(1), live: true)
        check(
            near(engine.panelWidth(for: monitor), 200),
            "live boundary tick: the reservation follows the dragged border (nothing did before)"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 776),
            "the tiling area grows under the hand in real time"
        )
        let dockFrame = engine.lastApplied[WindowId(10)]
        check(
            dockFrame != nil && near(dockFrame!.width, 200) && near(dockFrame!.x, 792),
            "the dock re-glues to the moving boundary live (one splitter from both sides)"
        )

        engine.panelWidthsByDisplay[monitor.display] = nil
        engine.applyUserResize(id: WindowId(1), live: false)
        check(
            near(engine.panelWidth(for: monitor), 200),
            "the release saves the interpreted boundary width"
        )
        let snapshot = engine.snapshotForPersistence()
        check(
            near(snapshot.monitors[0].panelWidth ?? 0, 200),
            "the boundary resize persists like a dock-side resize"
        )

        check(
            near(
                Engine.panelWidthFromBoundaryDelta(-1000, currentWidth: 250, workAreaWidth: 1000),
                600
            ),
            "growing the dock past the 60% share clamps"
        )
        check(
            near(
                Engine.panelWidthFromBoundaryDelta(1000, currentWidth: 250, workAreaWidth: 1000),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(top)
        engine.catalog.register(bottom)
        engine.catalog.register(docked)
        check(engine.adoptPanelWindowsIfVacant(), "fixture docks")
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: LayoutPolicy(visibleColumns: 2))
        workspace.state.columns[0].append(WindowId(2))
        engine.relayout(monitor: monitor, animated: false)
        let origin = workspace.state
        check(
            near(engine.lastApplied[WindowId(1)]!.height, 388)
                && near(engine.lastApplied[WindowId(2)]!.y, 404),
            "fixture baseline: two equal rows in the boundary column"
        )

        top.frame = Box(x: 8, y: 8, width: 756, height: 448)
        engine.applyUserResize(id: WindowId(1), live: true)
        check(
            near(engine.panelWidth(for: monitor), 220),
            "live corner tick: the right edge still drives the dock reservation"
        )
        let liveTop = engine.lastApplied[WindowId(1)]
        check(
            liveTop != nil && near(liveTop!.width, 756) && near(liveTop!.height, 448),
            "live corner tick: the row split follows the bottom edge in the same gesture"
        )
        check(
            near(engine.lastApplied[WindowId(2)]!.y, 464)
                && near(engine.lastApplied[WindowId(2)]!.height, 328),
            "live corner tick: the lower row gives the height back"
        )
        let liveDock = engine.lastApplied[WindowId(10)]
        check(
            liveDock != nil && near(liveDock!.x, 772) && near(liveDock!.width, 220),
            "live corner tick: the dock re-glues to the moving boundary"
        )

        workspace.state = origin
        engine.panelWidthsByDisplay[monitor.display] = nil
        engine.applyUserResize(id: WindowId(1), live: false)
        check(
            near(engine.panelWidth(for: monitor), 220)
                && near(engine.lastApplied[WindowId(1)]!.height, 448),
            "release: both the dock width and the row split land together"
        )
        let snapshot = engine.snapshotForPersistence()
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(record(WindowId(20), "kitty", "zsh — dotfiles", parked: false))
        check(!engine.adoptPanelWindowsIfVacant(), "an unfiltered-title kitty window docks nothing")

        engine.catalog.register(record(WindowId(10), "Vivaldi", "Tabs", parked: true))
        engine.catalog.register(record(WindowId(21), "kitty", "overflow-panel second", parked: true))
        check(engine.setPanel(.on), "setPanel(on) opens the multi-slot dock")
        check(
            engine.panelSelectedWindow() == WindowId(10) && engine.panel?.open == true,
            "slot 0 (Vivaldi) shows first"
        )
        check(engine.isPanelWindow(WindowId(21)), "the second kitty docks into slot 1")
        check(
            engine.lastApplied[WindowId(21)] != nil
                && near(engine.lastApplied[WindowId(21)]!.x, 999),
            "the hidden slot's window parks bottom-right"
        )
        let reserved = engine.tilingArea(for: monitor).width
        check(near(reserved, 1000 - 16 - 300 - 8), "the open dock reserves its strip")

        engine.cyclePanel(1)
        check(engine.panelSelectedWindow() == WindowId(21), "cycling selects the next slot")
        let dockFrame = engine.panelFrame(for: monitor)
        let shown = engine.lastApplied[WindowId(21)]
        check(
            shown != nil && near(shown!.x, dockFrame.x) && near(shown!.width, dockFrame.width),
            "the newly selected window takes the dock frame"
        )
        check(
            engine.lastApplied[WindowId(10)] != nil
                && near(engine.lastApplied[WindowId(10)]!.x, 999),
            "the previous window parks"
        )
        check(
            near(engine.tilingArea(for: monitor).width, reserved),
            "cycling never changes the reservation"
        )

        engine.cyclePanel(1)
        check(engine.panelSelectedWindow() == WindowId(10), "cycling wraps forward to slot 0")
        engine.cyclePanel(-1)
        check(engine.panelSelectedWindow() == WindowId(21), "cycling wraps backward to the last slot")

        engine.cyclePanel(-1)
        engine.panelWindowDestroyed(WindowId(10))
        check(
            near(engine.tilingArea(for: monitor).width, reserved),
            "freeing the shown slot while open keeps the reservation (recovery in flight)"
        )
        check(engine.isPanelWindow(WindowId(21)), "the other slot keeps its window")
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

        let shorter = Self.isolatedEngine(config: fixture([vivaldi, kitty]), monitors: [monitor])
        let dock = shorter.panelFrame(for: monitor)
        shorter.catalog.register(record(WindowId(10), "Vivaldi", ""))
        shorter.catalog.register(record(WindowId(11), "kitty", "overflow-panel"))
        check(shorter.setPanel(.on), "fixture A: the two-slot dock opens")
        shorter.cyclePanel(1)
        check(shorter.panelSelectedWindow() == WindowId(11), "fixture A: the removed slot is the shown one")
        shorter.togglePanelMaximize()
        check(shorter.panelMaximized, "fixture A: the shown slot maximizes")

        let one = fixture([vivaldi])
        shorter.reloadConfig(one)

        check(
            one.panel.apps.indices.contains(shorter.panel?.selected ?? -1),
            "a reload that removes slots clamps the selection into the new list"
        )
        check(
            !shorter.panelMaximized,
            "a reload that clamps the shown slot clears the maximize"
        )
        check(
            shorter.panelShownFrame(for: monitor) == dock,
            "the clamped slot's frame is the dock box, not the maximize box"
        )
        check(
            (shorter.panel?.windows ?? [:]).keys.allSatisfy { one.panel.apps.indices.contains($0) },
            "no dock slot survives that the new config does not define"
        )
        check(
            !shorter.isPanelWindow(WindowId(11)),
            "the removed slot's window leaves the dock"
        )
        check(
            shorter.lastApplied[WindowId(10)] == dock,
            "the clamped slot's window is written at the dock strip"
        )
        check(
            near(shorter.tilingArea(for: monitor).width, tilingWidth),
            "a reload off a maximized dock reserves the strip again"
        )
        check(
            shorter.lastApplied[WindowId(11)] == nil,
            "the removed window keeps no frame the dock wrote"
        )

        let stale = Self.isolatedEngine(config: fixture([vivaldi, kitty]), monitors: [monitor])
        stale.catalog.register(record(WindowId(20), "Vivaldi", ""))
        check(stale.setPanel(.on), "fixture B: the dock opens")
        stale.panel?.selected = 1
        check(stale.panelSelectedWindow() == nil, "fixture B: the selection points past the end")

        stale.reloadConfig(fixture([vivaldi]))

        check(
            stale.panel?.selected == 0 && stale.panelSelectedWindow() == WindowId(20),
            "a stale past-the-end selection clamps onto the configured slot's window"
        )
        check(
            stale.lastApplied[WindowId(20)] == dock,
            "the clamped window keeps the dock frame instead of being parked"
        )
        check(
            near(stale.tilingArea(for: monitor).width, tilingWidth),
            "the shown dock reserves its strip again after the clamp"
        )

        let vacant = Self.isolatedEngine(config: fixture([vivaldi, kitty]), monitors: [monitor])
        vacant.catalog.register(record(WindowId(21), "kitty", "overflow-panel"))
        let fresh = record(WindowId(22), "Vivaldi", "")
        fresh.frame = Box(x: 40, y: 100, width: 300, height: 200)
        vacant.catalog.register(fresh)
        vacant.panel = Engine.PanelState(windows: [1: WindowId(21)], selected: 1, open: true)
        vacant.togglePanelMaximize()
        check(vacant.panelMaximized, "fixture C: the shown slot maximizes")
        vacant.panelLastLaunchAt[0] = CFAbsoluteTimeGetCurrent() + 3600
        vacant.reloadConfig(fixture([vivaldi]))

        check(
            vacant.panel?.selected == 0 && vacant.panel?.open == true,
            "a vacant clamp keeps the open dock on the remaining slot"
        )
        check(
            !vacant.panelMaximized,
            "a vacant clamp clears the maximize with the slot it replaced"
        )
        check(
            vacant.panelContentSince != nil && vacant.panelLaunchPending,
            "a vacant clamp arms the content recovery and its launch wait"
        )
        check(
            !vacant.isPanelWindow(WindowId(22)) && vacant.panel?.windows[0] == nil,
            "a reload clamp refills under the background rule and leaves a fresh window out of the dock"
        )
        check(
            near(vacant.tilingArea(for: monitor).width, tilingWidth),
            "the strip stays reserved while the vacated slot refills"
        )
        vacant.panelRecoverySweep(now: (vacant.panelContentSince ?? 0) + Engine.panelRecoveryTimeout)
        check(
            vacant.panel?.open != true && near(vacant.tilingArea(for: monitor).width, 1000.0 - 16),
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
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
        engine.catalog.register(record)

        check(
            engine.panelWantsTitleDecision(record, titleKnown: false),
            "unknown-title window of a filtered slot is held"
        )
        engine.deferred.regionHolds.insert(WindowId(10))
        check(
            engine.adoptPanelWindowsIfVacant() == false,
            "the sweep leaves held windows alone"
        )

        record.title = "overflow-panel second"
        engine.regionTitleKnown(WindowId(10))
        check(
            engine.panelSelectedWindow() == WindowId(10) || engine.panel?.windows[0] == WindowId(10),
            "a matching title docks the held window into its slot"
        )
        check(
            engine.deferred.regionHolds.isEmpty,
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
        engine.catalog.register(ordinary)
        engine.deferred.regionHolds.insert(WindowId(11))
        ordinary.title = "~/github/dotfiles"
        engine.regionTitleKnown(WindowId(11))
        let workspace = engine.store.workspaces(for: monitor.id)[0]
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
        func fixture() -> Engine {
            let engine = Self.isolatedEngine(config: config, monitors: [monitor])
            engine.readPointerLocation = { Point(x: 200, y: 200) }
            return engine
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

        let created = fixture()
        let ordinary: WindowId = 950_201
        created.windowCreated(ordinary, draft: draft(ordinary, title: "~/github/dotfiles"))
        created.applier.flushAndWait()
        let workspace = created.store.workspaces(for: monitor.id)[0]
        check(
            workspace.state.columns.flatMap { $0 }.contains(ordinary),
            "a known-title window of the panel app that does not carry the marker is tiled, not held"
        )
        check(
            created.lastApplied[ordinary] == created.tilingArea(for: monitor),
            "the known-title window is written at its tiling slot"
        )

        let scanned = fixture()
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
        scanned.catalog.register(record)
        scanned.adoptCreatedWindow(record)
        scanned.applier.flushAndWait()
        check(
            scanned.assignment(of: found) != nil,
            "a scanned known-title window of the panel app is tiled, not held"
        )
        check(
            scanned.lastApplied[found] == scanned.tilingArea(for: monitor),
            "the scanned known-title window is written at its tiling slot"
        )

        let docked = fixture()
        docked.panel = Engine.PanelState(windows: [:], selected: 0, open: true)
        let dedicated: WindowId = 950_203
        docked.windowCreated(dedicated, draft: draft(dedicated, title: "overflow-panel — second"))
        docked.applier.flushAndWait()
        check(docked.isPanelWindow(dedicated), "a known marker title docks into its vacant slot")
        check(
            docked.lastApplied[dedicated] == docked.panelFrame(for: monitor),
            "the docked window is written at the dock strip"
        )
    }

    /// The panel's dock is the build's reserved region; a plugin reaching it
    /// through the host fills it or returns it to the dock, set rather than toggled.
    mutating func panelReservedRegionFillIsIdempotent() {
        let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "self-test")]
        let delegate = DaemonDelegate(load: ConfigLoad(config: config), configPath: "")
        delegate.engine.store.replaceMonitorsPreservingContexts([monitor])
        delegate.engine.catalog.register(Self.isolatedRecord(WindowId(10), on: monitor, space: 7))
        delegate.engine.panel = Engine.PanelState(windows: [0: WindowId(10)], selected: 0, open: true)
        delegate.engine.focusedWindowID = WindowId(10)
        let host = PluginHostHandle(engine: delegate.engine, owner: "self-test")
        check(host.reservedRegionMonitor(window: WindowId(10), at: nil) == monitor.id,
              "a focused panel window reports its monitor as the reserved region")
        delegate.engine.focusedWindowID = nil
        check(host.reservedRegionMonitor(window: nil, at: nil) == nil, "no panel focus and no pointer report no region")
        let dock = delegate.engine.panelFrame(for: monitor)
        check(host.reservedRegionMonitor(window: nil, at: Point(x: dock.x + dock.width / 2, y: dock.y + dock.height / 2)) == monitor.id,
              "the pointer over the dock reports its monitor as the reserved region")
        check(host.reservedRegionMonitor(window: nil, at: Point(x: 300, y: 700)) == nil,
              "the pointer over the columns reports no region")
        for (action, expected) in [(FillAction.off, false), (.on, true), (.on, true), (.off, false), (.off, false)] {
            host.setReservedRegionFill(action, on: monitor.id)
            check(delegate.engine.panelMaximized == expected, "reserved region fill \(action) sets, rather than toggles, its state")
        }
        let before = delegate.engine.panelMaximized
        host.setReservedRegionFill(.toggle, on: monitor.id + 1)
        check(delegate.engine.panelMaximized == before, "a fill on a monitor without the dock changes nothing")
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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for (id, owner, title) in [
            (WindowId(10), "Vivaldi", ""),
            (WindowId(21), "kitty", "overflow-panel second"),
        ] {
            engine.catalog.register(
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
        _ = engine.setPanel(.on)
        check(engine.panelSelectedWindow() == WindowId(10), "slot 0 shows")
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "open dock reserves its strip"
        )

        engine.togglePanelMaximize()
        check(engine.panelMaximized, "toggle maximizes the shown panel window")
        let full = engine.tilingArea(for: monitor)
        check(
            near(full.width, 1000 - 16) && near(full.x, 8),
            "maximized panel reserves nothing (tiling area expands underneath)"
        )
        let frame = engine.lastApplied[WindowId(10)]
        check(
            frame != nil && near(frame!.x, 8) && near(frame!.width, 1000 - 16),
            "the maximized panel covers the whole outer-gap-inset work area"
        )

        engine.togglePanelMaximize()
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "unmaximize restores the reservation"
        )
        let docked = engine.lastApplied[WindowId(10)]
        check(
            docked != nil && near(docked!.x, 1000 - 8 - 300),
            "unmaximize re-glues the window to the dock box"
        )

        engine.togglePanelMaximize()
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
        engine.catalog.register(witness)
        let witnessWorkspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&witnessWorkspace.state, WindowId(31), nil, policy: LayoutPolicy(visibleColumns: 2))
        engine.relayout(monitor: monitor, animated: false)
        let maximizedWitness = engine.lastApplied[WindowId(31)]
        check(
            maximizedWitness != nil && near(maximizedWitness!.width, 1000 - 16),
            "the tiled witness spans the maximize-expanded tiling area"
        )
        engine.cyclePanel(1)
        check(
            !engine.panelMaximized,
            "switching slots clears the panel maximize"
        )
        check(
            near(engine.tilingArea(for: monitor).width, 1000 - 16 - 300 - 8),
            "after the slot switch the new window docks at the reserved strip"
        )
        let cycledWitness = engine.lastApplied[WindowId(31)]
        check(
            cycledWitness != nil && near(cycledWitness!.width, 1000 - 16 - 300 - 8),
            "cycling off a maximized panel republishes the tiled frames at the reserved width immediately"
        )
    }

    mutating func panelFocusIsNotStolen() {
        FocusController.livenessCheck = { _ in true }
        defer {
            AXKernel.queue.sync {}
            AXKernel.lane(for: 111).sync {}
            FocusController.livenessCheck = { NSRunningApplication(processIdentifier: $0) != nil }
        }
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(10),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        )
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(99),
                pid: 111,
                element: element,
                appElement: element,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        )
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(10), nil, policy: engine.modelPolicy())
        engine.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: true)

        _ = engine.requestFocus(WindowId(10))
        engine.acknowledgeFocusReport(WindowId(99), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.focusedWindowID == WindowId(99),
            "a focus report naming the docked window is never an activation echo"
        )

        engine.focusedWindowID = WindowId(10)
        let panelSurfaces = [
            AXKernel.ScreenSurface(
                id: WindowId(100), pid: 111, layer: 101,
                frame: Box(x: 850, y: 300, width: 140, height: 200)
            ),
            AXKernel.ScreenSurface(
                id: WindowId(99), pid: 111, layer: 0,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            ),
        ]
        engine.focusWindow(at: Point(x: 900, y: 400), surfaces: { panelSurfaces })
        check(
            engine.focusedWindowID == WindowId(10),
            "follow-mouse over a panel popup does not focus the dock underneath"
        )

        let record = engine.catalog.records[WindowId(10)]!
        let lane = AXKernel.lane(for: record.pid)
        var coalescedWrites = 0
        AXKernel.queue.sync {
            FocusController.focusAsync(record, raise: true, apply: { _, _ in coalescedWrites += 1 })
            engine.focusArbiter.noteUserInteraction()
        }
        AXKernel.queue.sync {}
        lane.sync {}
        check(coalescedWrites == 0, "mouse-down cancels focus before the coalescing hop")

        for cancel in [false, true, false] {
            var writes = 0
            lane.sync {
                AXKernel.queue.sync {
                    FocusController.focusAsync(record, raise: true, apply: { _, _ in writes += 1 })
                }
                AXKernel.queue.sync {}
                if cancel { engine.focusArbiter.noteUserInteraction() }
            }
            lane.sync {}
            check(
                writes == (cancel ? 0 : 1),
                cancel
                    ? "mouse-down cancels focus already queued on the PID lane"
                    : "focus without an intervening click reaches the PID lane writer"
            )
        }

        engine.focusedWindowID = WindowId(10)
        engine.focusWindow(at: Point(x: 900, y: 400), surfaces: { Array(panelSurfaces.dropFirst()) })
        check(
            engine.focusedWindowID == WindowId(99),
            "pointer over the dock focuses the docked window"
        )
        engine.focusWindow(at: Point(x: 900, y: 400), surfaces: { Array(panelSurfaces.dropFirst()) })
        check(
            engine.focusedWindowID == WindowId(99),
            "pointer over the dock is idempotent once the dock holds focus"
        )

        check(
            Engine.panFocusTarget(
                focused: engine.focusedWindowID,
                visibleOrder: [WindowId(10)],
                pageAnchor: WindowId(10),
                focusedIsPanel: engine.isPanelWindow(engine.focusedWindowID ?? WindowId(0))
            ) == nil,
            "the pan focus handoff keeps the docked panel focused"
        )

        check(
            engine.panelContains(Point(x: 900, y: 400)),
            "panelContains matches the dock frame of the shown window"
        )
        check(
            !engine.panelContains(Point(x: 100, y: 100)),
            "panelContains excludes the tiling area"
        )
        engine.panel?.open = false
        check(
            !engine.panelContains(Point(x: 900, y: 400)),
            "a closed panel owns no pointer area"
        )
        engine.panel?.open = true
        check(
            Engine.shouldAdoptFrontmostFocus(
                id: WindowId(99), currentFocus: WindowId(10), known: true, assigned: false, isPanel: true
            ),
            "frontmost heal adopts the docked window (no assignment, no focus event when already key)"
        )
        check(
            !Engine.shouldAdoptFrontmostFocus(
                id: WindowId(99), currentFocus: WindowId(99), known: true, assigned: false, isPanel: true
            ),
            "frontmost heal is a no-op when the dock already holds focus"
        )
        check(
            !Engine.shouldAdoptFrontmostFocus(
                id: WindowId(77), currentFocus: WindowId(10), known: true, assigned: false, isPanel: false
            ),
            "frontmost heal still refuses unassigned non-panel windows"
        )

        check(
            Engine.shouldProbeFrontmostFocus(focused: nil, focusedPid: nil, frontmostPid: 501),
            "a nil focus model always probes"
        )
        check(
            !Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: 501, frontmostPid: 501),
            "agreement with the frontmost app skips the probe"
        )
        check(
            Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: 502, frontmostPid: 501),
            "a different app in front probes"
        )
        check(
            Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: nil, frontmostPid: 501),
            "a focused record that vanished probes"
        )

        check(
            FocusController.needsMainFallback(reported: WindowId(10), target: WindowId(11)),
            "a key window the app did not adopt falls back to AXMain"
        )
        check(
            !FocusController.needsMainFallback(reported: WindowId(11), target: WindowId(11)),
            "an adopted key window skips the AXMain fallback"
        )
        check(
            FocusController.needsMainFallback(reported: nil, target: WindowId(11)),
            "an app that reports no key window falls back to AXMain"
        )
    }

    mutating func panelSnapshotSurvivesPanelFocus() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: engine.modelPolicy())
        engine.focusedWindowID = WindowId(1)
        engine.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: true)
        engine.focusedWindowID = WindowId(99)

        let snapshot = engine.snapshotForPersistence()
        check(
            snapshot.focusedWindowID == nil,
            "the docked window is dropped from snapshot focus (outside the membership graph)"
        )
        check(StatePersistence.isValid(snapshot), "snapshot with panel focus stays valid")
    }
}
