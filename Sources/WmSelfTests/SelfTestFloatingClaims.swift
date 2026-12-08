@testable import WmCore
import ApplicationServices
import Foundation

extension SelfTest {
    mutating func floatingClaims() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let window = WindowId(771_001)
        let other = WindowId(771_002)
        let first = engine.claimFloatingWindow(window, owner: "caps-overlay")
        let second = engine.claimFloatingWindow(window, owner: "wallpaper")
        check(
            first && second && engine.catalog.floatingOwners[window] == ["caps-overlay", "wallpaper"],
            "two owners claim one window: both claims are accepted and both owners are recorded"
        )
        check(
            engine.catalog.floatingWindowIDs == [window] && engine.isFloatingWindow(window),
            "the union holds the window and isFloatingWindow answers true"
        )

        engine.releaseFloatingWindow(window, owner: "wallpaper")
        check(
            engine.catalog.floatingOwners[window] == ["caps-overlay"]
                && engine.catalog.floatingWindowIDs == [window] && engine.isFloatingWindow(window),
            "releasing one owner keeps the other's claim and the window stays floating"
        )
        engine.releaseFloatingWindow(window, owner: "caps-overlay")
        check(
            engine.catalog.floatingOwners[window] == nil && engine.catalog.floatingWindowIDs.isEmpty
                && !engine.isFloatingWindow(window),
            "releasing the last owner makes the window not floating"
        )

        engine.claimFloatingWindow(other, owner: "caps-overlay")
        engine.releaseFloatingWindow(other, owner: "wallpaper")
        engine.releaseFloatingWindow(window, owner: "wallpaper")
        check(
            engine.catalog.floatingOwners == [other: ["caps-overlay"]],
            "a release by an owner that never claimed the window, or of a window nobody claimed, changes nothing"
        )
        engine.claimFloatingWindow(other, owner: "wallpaper")
        engine.releaseOwnedWindow(other)
        check(
            engine.catalog.floatingOwners.isEmpty && !engine.isFloatingWindow(other),
            "the release of an owned window drops every owner's claim on it"
        )

        var accepted = true
        let lines = capturedStderr { accepted = engine.claimFloatingWindow(window, owner: "") }
        check(
            !accepted && engine.catalog.floatingOwners[window] == nil && lines == [
                "[wm] floating window 771001 refused: a claim is made under a plugin's name",
            ],
            "a claim without an owner returns false, records nothing and writes one line"
        )

        let caps = PluginHostHandle(engine: engine, owner: "caps-overlay")
        let wallpaper = PluginHostHandle(engine: engine, owner: "wallpaper")
        caps.claimFloatingWindow(window)
        wallpaper.claimFloatingWindow(window)
        wallpaper.claimFloatingWindow(other)
        check(
            engine.catalog.floatingOwners == [window: ["caps-overlay", "wallpaper"], other: ["wallpaper"]],
            "a handle claims under its own name: two handles over one engine record two owners"
        )
        caps.releaseFloatingWindow(window)
        check(
            engine.catalog.floatingOwners == [window: ["wallpaper"], other: ["wallpaper"]]
                && caps.isFloatingWindow(window) && caps.isFloatingWindow(other),
            "a handle releases under its own name only and answers isFloatingWindow from the union"
        )

        var ended: PluginHostHandle? = PluginHostHandle(engine: engine, owner: "controller-mode")
        ended?.claimFloatingWindow(window)
        ended = nil
        check(
            engine.catalog.floatingOwners[window] == ["wallpaper", "controller-mode"],
            "a claim outlives the handle that made it: only a release or the window leaving the model drops it"
        )

        var scanned: Set<WindowId>?
        engine.catalog.readScan = { known, floating in
            scanned = floating
            return WindowCatalog.Scan(
                knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: []
            )
        }
        engine.catalog.refresh()
        check(scanned == [window, other], "the scan is given the union of every owner's claim")
        engine.catalog.readScan = nil

        let element = AXUIElementCreateSystemWide()
        let pinned = WindowRecord(
            windowID: WindowId(771_003), pid: 222, element: element, appElement: element,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        caps.claimFloatingWindow(pinned.windowID)
        wallpaper.claimFloatingWindow(pinned.windowID)
        engine.catalog.register(pinned)
        engine.adoptCreatedWindow(pinned)
        let claimedByTwo = engine.tiledAssignment(of: pinned.windowID) == nil
        caps.releaseFloatingWindow(pinned.windowID)
        engine.adoptCreatedWindow(pinned)
        let claimedByOne = engine.tiledAssignment(of: pinned.windowID) == nil
        check(
            claimedByTwo && claimedByOne,
            "a window claimed by two owners and then by one stays out of the tiling: adoption reads the union"
        )
        wallpaper.releaseFloatingWindow(pinned.windowID)
        engine.adoptCreatedWindow(pinned)
        check(
            engine.tiledAssignment(of: pinned.windowID) != nil,
            "the window tiles again once the last owner has released it"
        )
    }
}
