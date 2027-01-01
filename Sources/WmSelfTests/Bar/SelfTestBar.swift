import AppKit
import Foundation
import WmCore
import WmBarHost

extension SelfTest {
    mutating func barDisplayRules() {
        geometryMapping()
        notchPlacement()
        defaultGeometryRules()
        popupRules()
        dnsPopupRules()
        watchRules()
        tickRules()
        styleConstantsParity()
        barPanelViewLifetimeRules()
        centreClickRules()
    }

    private mutating func centreClickRules() {
        guard !NSScreen.screens.isEmpty else { return }
        final class CentrePlugin: BarPlugin {
            init(context: BarContext) {}
            func start() {}
            func stop() {}
            func makeItem(for slot: BarSlot) -> (any BarItem)? {
                switch slot {
                case .center: FixtureItem(120)
                case .body: FixtureItem(456)
                default: nil
                }
            }
        }
        let controller = BarController(
            barPlugins: [("centre", CentrePlugin(context: BarContext(settings: .fixture([:], plugin: "centre"))))]
        )
        controller.start()
        defer { controller.closePopupKeepWatch(); controller.stop() }
        SelfTest.drainMainQueue()
        controller.barPanelViews.forEach { $0.layoutSubtreeIfNeeded() }
        guard let frame = controller.centreScreenFrames.first(where: { $0 != .zero }),
            let view = controller.barPanelViews.first, let window = view.window
        else {
            check(false, "the bar places the centre item on this display")
            return
        }
        let centre = NSPoint(x: frame.midX, y: frame.midY)
        // The watch sees the press before the window server delivers the same mouseDown to the view.
        controller.stepWatch(pressed: true, rightPressed: false, at: centre)
        let opened = controller.isPopupOpen
        let local = NSPoint(x: centre.x - window.frame.minX, y: centre.y - window.frame.minY)
        if let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: local, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) {
            view.mouseDown(with: event)
        }
        check(
            opened && controller.isPopupOpen,
            "one press on the centre item opens the popup and the view's own mouseDown leaves it open (opened \(opened), open after the click \(controller.isPopupOpen))"
        )
    }

    private mutating func defaultGeometryRules() {
        let strip = NSRect(x: 0, y: 0, width: 1600, height: 57)
        let center = BarGeometry.centerFrame(extent: 256, bounds: strip)
        check(
            center == NSRect(x: 672, y: 0, width: 256, height: 57)
                && BarGeometry.leadingFrames(extents: [178], centerMinX: center.minX, notchLeftEdge: nil, bounds: strip)
                    == [NSRect(x: 486, y: 0, width: 178, height: 57)],
            "with the clock plugin's 256 pt centre item the centre slot is the same 672..928 band the clock label occupied, and the leading row still ends at 486"
        )
        check(
            BarGeometry.popupHeight(bodyExtent: 456, sectionExtents: [164, 58], titleHeight: PopupView.titleHeight) == 500
                && BarGeometry.popupColumns(bodyExtent: 456, sectionExtents: [164, 58], titleHeight: PopupView.titleHeight) == 2
                && BarGeometry.popupWidth(screenWidth: 2560, notchWidth: 347, columns: 2) == 1041
                && BarGeometry.popupColumnWidth(totalWidth: 1041, columns: 2) == 520,
            "the default popup keeps its 500 pt height as a 456 pt calendar body beside two sections, two columns of notch * 1.5 at 520 pt each"
        )
    }

    private mutating func tickRules() {
        let controller = BarController()
        controller.stepWatch(pressed: false, rightPressed: false, at: NSPoint(x: 20, y: 28))
        check(controller.placementBuilds == 0,
              "a tick that forwards no press builds no press placements (\(controller.placementBuilds))")
        let pressed = BarController()
        pressed.stepWatch(pressed: true, rightPressed: false, at: NSPoint(x: 20, y: 28))
        check(pressed.placementBuilds == 1,
              "the tick a press begins on builds them once (\(pressed.placementBuilds))")

        let barFrames = [NSRect(x: 0, y: 1023, width: 1920, height: 57)]
        check(
            !BarController.shouldTrackMouseEvent(
                popupOpen: false, point: NSPoint(x: 500, y: 500), barFrames: barFrames, watchActive: false
            ),
            "mouse clicks outside the bar while idle do not wake the 20 Hz bar watch timer"
        )
        check(
            BarController.shouldTrackMouseEvent(
                popupOpen: false, point: NSPoint(x: 500, y: 1050), barFrames: barFrames, watchActive: false
            )
                && BarController.shouldTrackMouseEvent(
                    popupOpen: true, point: NSPoint(x: 500, y: 500), barFrames: barFrames, watchActive: false
                )
                && BarController.shouldTrackMouseEvent(
                    popupOpen: false, point: NSPoint(x: 500, y: 500), barFrames: barFrames, watchActive: true
                ),
            "mouse events inside a bar panel, with a popup open, or while a bar press is active are tracked"
        )
    }

    private mutating func watchRules() {
        let strip = NSRect(x: 0, y: 0, width: 1512, height: 57)
        let center = BarGeometry.centerFrame(extent: 120, bounds: strip)
        let popupFrame = NSRect(x: 235.5, y: -500, width: 1041, height: 500)
        let inCenter = NSPoint(x: center.midX, y: 28)
        let outside = NSPoint(x: 20, y: 28)
        var watch = BarWatch()
        let opened = watch.step(pressed: true, rightPressed: false, at: inCenter, centerFrames: [center], popupFrame: nil)
        let afterOpen = watch.step(pressed: false, rightPressed: false, at: inCenter, centerFrames: [center], popupFrame: popupFrame)
        let closedBySecondPress = watch.step(pressed: true, rightPressed: false, at: inCenter, centerFrames: [center], popupFrame: popupFrame)
        let afterSecondPress = watch.step(pressed: false, rightPressed: false, at: inCenter, centerFrames: [center], popupFrame: popupFrame)
        let closedByOutsidePress = watch.step(pressed: true, rightPressed: false, at: outside, centerFrames: [center], popupFrame: popupFrame)
        let afterOutsidePress = watch.step(pressed: false, rightPressed: false, at: outside, centerFrames: [center], popupFrame: popupFrame)
        check(
            [afterOpen, afterSecondPress, afterOutsidePress].allSatisfy {
                !$0.leftEdge && !$0.rightEdge && $0.openSlot == nil && !$0.close
            },
            "releasing the mouse sends no press and leaves the popup alone"
        )
        var suppressed = BarWatch()
        suppressed.suppressNextOpen()
        let suppressedPress = suppressed.step(pressed: true, rightPressed: false, at: inCenter, centerFrames: [center], popupFrame: nil)
        check(
            opened.openSlot == 0 && opened.leftEdge
                && closedBySecondPress.close && closedBySecondPress.leftEdge
                && closedByOutsidePress.close
                && suppressedPress.openSlot == nil && suppressedPress.leftEdge,
            "a press in a placed centre slot opens the popup, a press in it again or outside it closes the popup, and a suppressed press opens nothing"
        )
        var rightWatch = BarWatch()
        let rightClick = rightWatch.step(pressed: false, rightPressed: true, at: inCenter, centerFrames: [center], popupFrame: nil)
        var emptyWatch = BarWatch()
        let noCenter = emptyWatch.step(pressed: true, rightPressed: false, at: inCenter, centerFrames: [.zero], popupFrame: nil)
        check(
            rightClick.rightEdge && !rightClick.leftEdge && rightClick.openSlot == nil
                && noCenter.openSlot == nil,
            "a right press forwards an edge without opening the popup, and a press with no placed centre item opens nothing"
        )
    }

    private mutating func geometryMapping() {
        let primary = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let barFrame = BarGeometry.barFrame(screenFrame: primary)
        check(near(barFrame.maxY, primary.maxY), "bar pins to the top edge of its screen (position fixed; z-order handles the native bar)")
        check(near(barFrame.height, MonitorInfo.barHeight), "bar height matches the configured bar height")
        check(near(barFrame.width, primary.width), "bar spans the full display width")

        let offsetScreen = CGRect(x: -1920, y: -240, width: 1920, height: 1080)
        let offsetFrame = BarGeometry.barFrame(screenFrame: offsetScreen)
        check(
            offsetFrame.minX == offsetScreen.minX && near(offsetFrame.maxY, offsetScreen.maxY),
            "each display gets its own bar pinned to ITS top edge"
        )
    }

    private mutating func notchPlacement() {
        check(BarGeometry.isNotchedScreen(topInset: 56, deepestScreenTopInset: 56), "deepest inset screen is the built-in one")
        check(!BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 56), "external displays are never notch candidates")
        check(BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 0) == false, "single external-only setup has no notch drop")
    }

    private mutating func popupRules() {
        check(BarController.watchInterval <= 0.1, "the centre slot watch polls fast enough to catch short presses")
        let slots = [
            NSRect(x: 0, y: 0, width: 200, height: 57),
            NSRect(x: 300, y: 0, width: 200, height: 57),
        ]
        check(BarController.centerItemIndex(containing: NSPoint(x: 100, y: 28), frames: slots) == 0, "the centre hit-test resolves the first screen")
        check(BarController.centerItemIndex(containing: NSPoint(x: 400, y: 28), frames: slots) == 1, "the centre hit-test resolves the second screen")
        check(BarController.centerItemIndex(containing: NSPoint(x: 250, y: 28), frames: slots) == nil, "the gap between centre slots is not a click target")
        check(BarController.centerItemIndex(containing: NSPoint(x: 0, y: 0), frames: [.zero]) == nil, "zero-frame placeholder screens never match")

        let rect = NSRect(x: 10, y: 20, width: 288, height: 238)
        let path = BarGeometry.islandBadgePath(in: rect)
        let box = path.boundingBoxOfPath
        check(abs(box.minX - rect.minX) < 0.5 && abs(box.maxX - rect.maxX) < 0.5, "badge spans the full width of its frame")
        check(abs(box.minY - rect.minY) < 0.5 && abs(box.maxY - rect.maxY) < 0.5, "badge height matches its frame")
        check(PopupBadgeShape.bottomRadius == 22, "bottom-only rounding radius stays put")

        check(
            BarGeometry.popupWidth(screenWidth: 2560, notchWidth: 347, columns: 2) == 1041,
            "popup width = two columns of notch * 1.5"
        )
        check(
            BarGeometry.popupWidth(screenWidth: 1000, notchWidth: 900, columns: 2) == 1000,
            "an absurd notch estimate is capped by the screen width"
        )
        for (screenWidth, notchWidth) in [(1512.0, 520.0), (1024.0, 520.0), (1024.0, 150.0), (2560.0, 520.0)] {
            let screen = NSRect(x: 0, y: 0, width: screenWidth, height: 1000)
            let width = PopupPanel.size(
                forScreenWidth: screen.width,
                notchWidth: CGFloat(notchWidth),
                columns: 2,
                height: 500
            ).width
            let left = BarGeometry.barFrame(screenFrame: screen).midX - width / 2
            check(
                width <= screenWidth,
                "the two-column popup is no wider than a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
            check(
                left >= 0 && left + width <= screenWidth,
                "the popup hangs inside a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
        }
        let estimated = BarGeometry.estimateNotchWidth(
            screenWidth: 1512,
            menuBarBandWindows: [
                (x: 560, width: 150), (x: 892, width: 150),
            ]
        )
        check(near(estimated, 182), "the notch is the empty run between the flanking band clusters")
        check(
            near(PopupPanel.size(forScreenWidth: 1512, notchWidth: CGFloat(estimated), columns: 2, height: 500).width, 546),
            "the popup is sized from the measured notch"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 850, width: 150)]
                ),
                205.0
            ),
            "a lone band cluster's outer margin is not a notch; it falls back to the physical ratio"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 130, width: 520), (x: 1250, width: 30), (x: 1330, width: 132)]
                ),
                205.0
            ),
            "band windows that all fail the centered filter fall back to the physical ratio"
        )
        check(
            near(BarGeometry.estimateNotchWidth(screenWidth: 1512, menuBarBandWindows: []), 205.0),
            "no band windows falls back to the 14\"/16\" physical ratio"
        )

        check(path.contains(CGPoint(x: rect.midX, y: rect.maxY - 1)), "top edge is solid — the badge hangs from the bar")
        check(
            !path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)),
            "bottom corners are rounded away like the Dynamic Island"
        )
    }

    private mutating func dnsPopupRules() {
        check(
            near(BarGeometry.popupHeight(bodyExtent: 456, sectionExtents: [], titleHeight: PopupView.titleHeight), 500),
            "the two-column popup keeps the historical 500pt height — DNS is added beside, not below"
        )
        check(
            near(PopupPanel.size(forScreenWidth: 1512, notchWidth: 347, columns: 2, height: 500).width, 1041),
            "popup width holds the body and DNS columns at notch * 1.5 each"
        )
        check(
            near(BarGeometry.popupColumnWidth(totalWidth: 614, columns: 2), 307),
            "the popup column keeps its single-column width inside the doubled popup"
        )
    }

    private mutating func styleConstantsParity() {
        check(near(MonitorInfo.barHeight, 57), "--bar height matches the measured native menu bar (57pt)")
        check(near(BarBackground.backgroundAlpha, 0.0), "background fill is fully transparent (tint removed)")
        check(
            NSWindow.Level.statusBar.rawValue == 25,
            "statusBar level stays 25 across SDKs"
        )
        let barLevel = NSWindow.Level.statusBar.rawValue + 1
        let popupLevel = barLevel + 1
        check(
            barLevel > CGWindowLevelForKey(.mainMenuWindow) && barLevel > NSWindow.Level.statusBar.rawValue,
            "bar sits ABOVE the always-visible macOS 26 native menu bar"
        )
        check(
            CGWindowLevelForKey(.popUpMenuWindow) > popupLevel,
            "popup menus still render above the bar stack"
        )
        check(
            CGWindowLevelForKey(.normalWindow) < barLevel,
            "bar covers normal app windows"
        )
    }

    private mutating func barPanelViewLifetimeRules() {
        let controller = BarController()
        weak var wired: BarPanelView?
        autoreleasepool {
            let view = BarPanelView(frame: NSRect(x: 0, y: 0, width: 1600, height: 57))
            controller.wirePanelView(view, slotIndex: 0)
            let cards = FixtureItem(178)
            view.setLeadingItems([cards])
            check(
                view.onCenterClicked != nil && view.onCenterFrameChanged != nil
                    && cards.isPlaced && cards.frame == NSRect(x: 614, y: 0, width: 178, height: 57),
                "wiring installs the bar view's two callbacks and places its leading item 8 pt left of the strip's centre"
            )
            wired = view
        }
        check(wired == nil, "a rebuilt bar releases the view it stopped showing")
    }
}
