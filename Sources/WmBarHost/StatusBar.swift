import AppKit
import CoreGraphics
import Foundation
import WmCore

let barPanelWindowLevel = NSWindow.Level.mainMenu

let barPopupWindowLevel = NSWindow.Level(
    rawValue: NSWindow.Level.statusBar.rawValue + 2
)

package enum BarBackground {
    package static let backgroundAlpha = 0.0
}

package struct BarItemPlacement {
    let item: any BarItem
    let frame: NSRect

    package init(item: any BarItem, frame: NSRect) {
        self.item = item
        self.frame = frame
    }

}

extension BarItem {
    package var isPlaced: Bool { superview != nil }
}

package final class BarController {
    private var panels: [(panel: NSPanel, view: BarPanelView)] = []
    private var screenObserver: NSObjectProtocol?

    private var popup: PopupPanel?
    /// Whether a popup is on screen, the centre items' screen frames and the bar views, for suites.
    package var isPopupOpen: Bool { popup != nil }
    package var centreScreenFrames: [NSRect] { centerScreenFrames }
    package var barPanelViews: [BarPanelView] { panels.map(\.view) }
    private var clickMonitors: [Any] = []
    private var centerScreenFrames: [NSRect] = []
    private var watchTimer: Timer?
    private var watch = BarWatch()
    private let barPlugins: [(name: String, plugin: any BarPlugin)]

    package init(barPlugins: [(name: String, plugin: any BarPlugin)] = []) {
        self.barPlugins = barPlugins
    }

    package func start() {
        rebuildPanels()
        startPlugins()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildPanels()
        }

        installClickDismissMonitors()
    }

    package func stop() {
        stopPlugins()
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        screenObserver = nil
        watchTimer?.invalidate()
        watchTimer = nil
        removeClickDismissMonitors()
        closePopup()
        releasePanels()
    }

    package func startPlugins() {
        for entry in barPlugins {
            entry.plugin.start()
        }
    }

    package func stopPlugins() {
        for entry in barPlugins.reversed() {
            entry.plugin.stop()
        }
    }

    private func rebuildPanels() {
        closePopup()
        releasePanels()
        buildPanels()
    }

    private func releasePanels() {
        panels.forEach {
            $0.view.removeLeadingItems()
            $0.view.removeCenterItem()
            $0.panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func buildPanels() {
        struct Candidate {
            let screen: NSScreen
            let displayID: MonitorId
            let isBuiltIn: Bool
        }
        let candidates = NSScreen.screens.compactMap { screen -> Candidate? in
            let deviceID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            guard let displayID = deviceID?.uint32Value else { return nil }
            return Candidate(screen: screen, displayID: displayID, isBuiltIn: CGDisplayIsBuiltin(displayID) == 1)
        }
        let anyBuiltIn = candidates.contains { $0.isBuiltIn }
        let shown = candidates.filter {
            MonitorInfo.showsBar(isBuiltIn: $0.isBuiltIn, anyBuiltInPresent: anyBuiltIn)
        }
        for (index, candidate) in shown.enumerated() {
            let screen = candidate.screen
            let barFrame = BarGeometry.barFrame(screenFrame: screen.frame)
            let panel = Self.makeBarPanel(initialFrame: barFrame)
            let view = BarPanelView(frame: NSRect(origin: .zero, size: barFrame.size))
            view.notchLeftEdge = screen.auxiliaryTopLeftArea
                .map { Double($0.maxX - screen.frame.minX) }
            wirePanelView(view, slotIndex: index)
            // The items are laid out once the view is in its panel: the centre frame is kept in
            // screen coordinates, which a view without a window has none of, and a panel that
            // keeps its size lays nothing out again.
            panel.contentView = view
            view.setCenterItem(firstItem(for: .center))
            view.setLeadingItems(makeItems(for: .leading))
            panel.setFrame(barFrame, display: false)
            panel.orderFrontRegardless()
            panels.append((panel, view))
        }
    }

    package func wirePanelView(_ view: BarPanelView, slotIndex index: Int) {
        view.onCenterClicked = { [weak self, weak view] _ in
            // The watch opens the popup for the press this click is, and the popup then covers
            // the bar: a click that still reaches this view only opens it.
            guard let self, let view else { return }
            self.openPopup(aroundView: view)
        }
        view.onCenterFrameChanged = { [weak self, weak view] localFrame in
            self?.storeCenterFrame(localFrame, of: view, slotIndex: index)
        }
    }

    package func makeItems(for slot: BarSlot) -> [any BarItem] {
        barPlugins.compactMap { $0.plugin.makeItem(for: slot) }
    }

    func firstItem(for slot: BarSlot) -> (any BarItem)? {
        for entry in barPlugins {
            if let item = entry.plugin.makeItem(for: slot) { return item }
        }
        return nil
    }

    private static func makeBarPanel(initialFrame: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = barPanelWindowLevel
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.colorSpace = .sRGB
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    package static let watchInterval: TimeInterval = 0.05

    /// Starts the short-lived press/popup watch timer only while a popup is open or a mouse
    /// button is held down, avoiding 20 Hz idle polling when the bar is at rest.
    private func ensureWatchActive() {
        guard watchTimer == nil else { return }
        let timer = Timer(timeInterval: Self.watchInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.stepWatch()
        }
        timer.tolerance = 0.02
        watchTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopWatchIfIdle(pressed: Bool, rightPressed: Bool) {
        guard popup == nil, !pressed, !rightPressed else { return }
        watchTimer?.invalidate()
        watchTimer = nil
    }

    /// How many ticks built the press placements.
    package private(set) var placementBuilds = 0

    private func stepWatch() {
        let buttons = NSEvent.pressedMouseButtons
        let pressed = buttons & (1 << 0) != 0
        let rightPressed = buttons & (1 << 1) != 0
        stepWatch(pressed: pressed, rightPressed: rightPressed, at: NSEvent.mouseLocation)
        if popup != nil || pressed || rightPressed {
            ensureWatchActive()
        } else {
            stopWatchIfIdle(pressed: pressed, rightPressed: rightPressed)
        }
    }

    /// One tick of the watch for the mouse buttons and the point given.
    package func stepWatch(pressed: Bool, rightPressed: Bool, at point: NSPoint) {
        let outcome = watch.step(
            pressed: pressed,
            rightPressed: rightPressed,
            at: point,
            centerFrames: centerScreenFrames,
            popupFrame: popup?.frame
        )
        if outcome.leftEdge || outcome.rightEdge {
            Self.forwardPresses(
                leftEdge: outcome.leftEdge,
                rightEdge: outcome.rightEdge,
                at: point,
                panels: pressPlacementsOnScreen(),
                popupFrame: popup?.frame
            )
        }
        if outcome.close {
            closePopup()
        }
        if let index = outcome.openSlot, panels.indices.contains(index) {
            openPopup(aroundView: panels[index].view)
        }
    }

    package static func centerItemIndex(containing point: NSPoint, frames: [NSRect]) -> Int? {
        frames.firstIndex { $0 != .zero && $0.contains(point) }
    }

    package static func shouldTrackMouseEvent(
        popupOpen: Bool,
        point: NSPoint,
        barFrames: [NSRect],
        watchActive: Bool
    ) -> Bool {
        if popupOpen || watchActive { return true }
        return barFrames.contains { $0 != .zero && $0.insetBy(dx: -2, dy: -2).contains(point) }
    }

    private func barScreenFrames() -> [NSRect] {
        panels.compactMap { $0.view.window?.frame }
    }

    package static func forwardPresses(
        leftEdge: Bool,
        rightEdge: Bool,
        at point: NSPoint,
        panels: [[BarItemPlacement]],
        popupFrame: NSRect?
    ) {
        if let popupFrame, popupFrame.insetBy(dx: -2, dy: -2).contains(point) { return }
        guard leftEdge || rightEdge else { return }
        for placements in panels {
            for placement in placements where placement.frame.contains(point) {
                let local = NSPoint(x: point.x - placement.frame.minX, y: point.y - placement.frame.minY)
                if leftEdge { placement.item.press(.left, at: local) }
                if rightEdge { placement.item.press(.right, at: local) }
                return
            }
        }
    }

    private func pressPlacementsOnScreen() -> [[BarItemPlacement]] {
        placementBuilds += 1
        return panels.map { entry in
            guard let window = entry.view.window else { return [] }
            let origin = window.frame.origin
            return entry.view.placedItems.compactMap { item in
                guard item.isPlaced else { return nil }
                return BarItemPlacement(item: item, frame: item.frame.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
    }

    private func storeCenterFrame(_ localFrame: NSRect?, of view: BarPanelView?, slotIndex: Int) {
        while centerScreenFrames.count <= slotIndex {
            centerScreenFrames.append(.zero)
        }
        guard let localFrame, let window = view?.window else {
            centerScreenFrames[slotIndex] = .zero
            return
        }
        centerScreenFrames[slotIndex] = NSRect(
            x: window.frame.minX + localFrame.minX,
            y: window.frame.minY + localFrame.minY,
            width: localFrame.width,
            height: localFrame.height
        )
    }

    private func openPopup(aroundView view: BarPanelView) {
        if popup != nil { return }
        guard let window = view.window else { return }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(window.frame.origin) })
            ?? window.screen ?? NSScreen.screens.first {
            showPopup(below: window.frame, screen: screen)
        }
    }

    static func currentNotchWidth(screen: NSScreen) -> Double {
        let screenWidth = Double(screen.frame.width)
        var bandWindows: [(x: Double, width: Double)] = []
        // The menu bar's band windows are on screen when they are measured: the shown list is a
        // fifth of every window of every Space, and a hidden menu bar is not a notch. (Dec 18)
        for window in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID).map(WindowList.parse) ?? [] {
            guard window.layer == 24 || window.layer == 25, let bounds = window.bounds,
                bounds.height <= 60, bounds.height > 0
            else { continue }
            bandWindows.append((x: bounds.x - Double(screen.frame.origin.x), width: bounds.width))
        }
        return BarGeometry.estimateNotchWidth(
            screenWidth: screenWidth,
            menuBarBandWindows: bandWindows
        )
    }

    private func showPopup(below barFrame: NSRect, screen: NSScreen) {
        closePopupKeepWatch()
        let notchWidth = Self.currentNotchWidth(screen: screen)
        let bodyItem = firstItem(for: .body)
        let headingItems = makeItems(for: .heading)
        let sectionItems = makeItems(for: .section)
        let bodyExtent = bodyItem?.extent ?? 0
        let sectionExtents = sectionItems.map(\.extent)
        let columns = BarGeometry.popupColumns(
            bodyExtent: bodyExtent,
            sectionExtents: sectionExtents,
            titleHeight: PopupView.titleHeight
        )
        guard columns > 0 else { return }
        let size = PopupPanel.size(
            forScreenWidth: screen.frame.width,
            notchWidth: notchWidth,
            columns: columns,
            height: BarGeometry.popupHeight(
                bodyExtent: bodyExtent,
                sectionExtents: sectionExtents,
                titleHeight: PopupView.titleHeight
            )
        )
        let notchDepth = Double(screen.safeAreaInsets.top)
        let overlapBand = max(0, notchDepth)
        let screenTopY = Double(screen.frame.maxY)
        let bandTop = barFrame.maxY + overlapBand
        let adjustedBand = max(0, bandTop - screenTopY)
        let totalHeight = size.height + CGFloat(adjustedBand)
        let frame = NSRect(
            x: barFrame.midX - size.width / 2,
            y: screenTopY - totalHeight,
            width: size.width,
            height: totalHeight
        )
        let panel = PopupPanel(
            frame: frame,
            contentTopInset: CGFloat(adjustedBand),
            columns: columns,
            onCloseRequested: { [weak self] in self?.closePopup() }
        )
        panel.view.setBarItems(heading: headingItems, body: bodyItem, section: sectionItems)
        panel.orderFrontRegardless()
        popup = panel
        ensureWatchActive()
    }

    package func closePopupKeepWatch() {
        popup?.view.removeBarItems()
        popup?.orderOut(nil)
        popup?.close()
        popup = nil
        let buttons = NSEvent.pressedMouseButtons
        stopWatchIfIdle(pressed: buttons & (1 << 0) != 0, rightPressed: buttons & (1 << 1) != 0)
    }

    private func closePopup() {
        if NSEvent.pressedMouseButtons & (1 << 0) != 0 {
            watch.suppressNextOpen()
        }
        closePopupKeepWatch()
    }

    /// The monitor objects themselves are kept: `as Any` on the optional result boxed the
    /// optional, and `removeMonitor` let a boxed optional through without removing anything, so
    /// every popup left two monitors behind. (Dec 18)
    private func installClickDismissMonitors() {
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown,
        ]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleMouseEvent(event)
        }) {
            clickMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }) {
            clickMonitors.append(monitor)
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown {
            if popup != nil { dismissPopupsForOutsideClick() }
            return
        }
        let point = NSEvent.mouseLocation
        guard Self.shouldTrackMouseEvent(
            popupOpen: popup != nil,
            point: point,
            barFrames: barScreenFrames(),
            watchActive: watchTimer != nil
        ) else { return }

        let buttons = NSEvent.pressedMouseButtons
        var pressed = buttons & (1 << 0) != 0
        var rightPressed = buttons & (1 << 1) != 0
        switch event.type {
        case .leftMouseDown:
            pressed = true
            stepWatch(pressed: pressed, rightPressed: rightPressed, at: point)
            ensureWatchActive()
        case .rightMouseDown:
            rightPressed = true
            stepWatch(pressed: pressed, rightPressed: rightPressed, at: point)
            ensureWatchActive()
        case .leftMouseUp:
            pressed = false
            stepWatch(pressed: pressed, rightPressed: rightPressed, at: point)
            if popup != nil || rightPressed {
                ensureWatchActive()
            } else {
                stopWatchIfIdle(pressed: false, rightPressed: false)
            }
        case .rightMouseUp:
            rightPressed = false
            stepWatch(pressed: pressed, rightPressed: rightPressed, at: point)
            if popup != nil || pressed {
                ensureWatchActive()
            } else {
                stopWatchIfIdle(pressed: false, rightPressed: false)
            }
        default:
            break
        }
    }

    private func dismissPopupsForOutsideClick() {
        let point = NSEvent.mouseLocation
        if Self.centerItemIndex(containing: point, frames: centerScreenFrames) != nil { return }
        if let popup, !popup.frame.insetBy(dx: -2, dy: -2).contains(point) {
            closePopup()
        }
    }

    private func removeClickDismissMonitors() {
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        clickMonitors.removeAll()
    }
}

package struct BarWatchOutcome: Equatable {
    package var leftEdge = false
    package var rightEdge = false
    package var openSlot: Int?
    package var close = false
}

package struct BarWatch: Equatable {
    private var wasPressed = false
    private var wasRightPressed = false
    private var suppressOpenUntilRelease = false

    package init(wasPressed: Bool = false, wasRightPressed: Bool = false, suppressOpenUntilRelease: Bool = false) {
        self.wasPressed = wasPressed
        self.wasRightPressed = wasRightPressed
        self.suppressOpenUntilRelease = suppressOpenUntilRelease
    }

    package mutating func suppressNextOpen() {
        suppressOpenUntilRelease = true
    }

    package mutating func step(
        pressed: Bool,
        rightPressed: Bool,
        at point: NSPoint,
        centerFrames: [NSRect],
        popupFrame: NSRect?
    ) -> BarWatchOutcome {
        let leftEdge = pressed && !wasPressed
        let rightEdge = rightPressed && !wasRightPressed
        let firstPress = !wasPressed
        wasPressed = pressed
        wasRightPressed = rightPressed
        if !pressed {
            suppressOpenUntilRelease = false
            guard rightPressed else { return BarWatchOutcome() }
        }
        var outcome = BarWatchOutcome()
        outcome.leftEdge = leftEdge
        outcome.rightEdge = rightEdge
        guard pressed else { return outcome }
        let index = BarController.centerItemIndex(containing: point, frames: centerFrames)
        let insidePopup = popupFrame?.insetBy(dx: -2, dy: -2).contains(point) ?? false
        if popupFrame != nil, index == nil, !insidePopup {
            outcome.close = true
        }
        guard firstPress, let index else { return outcome }
        if popupFrame == nil {
            guard !suppressOpenUntilRelease else { return outcome }
            suppressOpenUntilRelease = true
            outcome.openSlot = index
        } else if !insidePopup {
            outcome.close = true
        }
        return outcome
    }
}

package final class BarPanelView: NSView {
    private(set) var leadingItems: [any BarItem] = []
    private(set) var centerItem: (any BarItem)?

    var notchLeftEdge: Double? {
        didSet {
            performLayout()
            needsDisplay = true
        }
    }

    package var onCenterClicked: ((NSPoint) -> Void)?
    package var onCenterFrameChanged: ((NSRect?) -> Void)?

    private var centerHitFrame: NSRect?

    var placedItems: [any BarItem] {
        leadingItems + [centerItem].compactMap { $0 }
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    package override var wantsUpdateLayer: Bool { true }

    package override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        performLayout()
        needsDisplay = true
    }

    func setCenterItem(_ item: (any BarItem)?) {
        if let centerItem, centerItem !== item {
            centerItem.onExtentChanged = nil
            unplace(centerItem)
        }
        centerItem = item
        item?.onExtentChanged = { [weak self] in self?.performLayout() }
        performLayout()
    }

    func removeCenterItem() {
        guard let centerItem else { return }
        centerItem.onExtentChanged = nil
        unplace(centerItem)
        self.centerItem = nil
        centerHitFrame = nil
        onCenterFrameChanged?(nil)
    }

    package func setLeadingItems(_ items: [any BarItem]) {
        removeLeadingItems()
        leadingItems = items
        for item in items {
            item.onExtentChanged = { [weak self] in self?.layoutLeadingItems() }
        }
        layoutLeadingItems()
    }

    package func removeLeadingItems() {
        for item in leadingItems {
            item.onExtentChanged = nil
            unplace(item)
        }
        leadingItems = []
    }

    private func unplace(_ item: any BarItem) {
        guard item.isPlaced else { return }
        item.hidden()
        item.removeFromSuperview()
    }

    private func performLayout() {
        layoutCenterItem()
        layoutLeadingItems()
    }

    private func layoutCenterItem() {
        guard let centerItem, centerItem.extent > 0 else {
            if let centerItem { unplace(centerItem) }
            centerHitFrame = nil
            onCenterFrameChanged?(nil)
            return
        }
        let frame = BarGeometry.centerFrame(extent: centerItem.extent, bounds: bounds)
        centerHitFrame = frame
        centerItem.frame = frame
        if !centerItem.isPlaced {
            addSubview(centerItem)
            centerItem.shown()
        }
        onCenterFrameChanged?(frame)
    }

    private func layoutLeadingItems() {
        let frames = BarGeometry.leadingFrames(
            extents: leadingItems.map(\.extent),
            centerMinX: centerHitFrame?.minX,
            notchLeftEdge: notchLeftEdge,
            bounds: bounds
        )
        for (item, frame) in zip(leadingItems, frames) {
            if let frame {
                item.frame = frame
                if !item.isPlaced {
                    let anchor = (centerItem?.isPlaced == true) ? centerItem : nil
                    addSubview(item, positioned: .below, relativeTo: anchor)
                    item.shown()
                }
            } else {
                unplace(item)
            }
        }
    }

    private static let fillColor = NSColor.black
        .withAlphaComponent(CGFloat(BarBackground.backgroundAlpha)).cgColor

    package override func updateLayer() {
        layer?.backgroundColor = Self.fillColor
    }

    package override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let frame = centerHitFrame, frame.contains(point) {
            onCenterClicked?(point)
        }
    }

    package override var acceptsFirstResponder: Bool { false }
}

package final class PopupPanel: NSPanel {
    package static func size(forScreenWidth screenWidth: CGFloat, notchWidth: CGFloat, columns: Int, height: CGFloat) -> CGSize {
        CGSize(
            width: BarGeometry.popupWidth(screenWidth: screenWidth, notchWidth: notchWidth, columns: columns),
            height: height
        )
    }

    let view: PopupView

    init(
        frame: NSRect,
        contentTopInset: CGFloat,
        columns: Int,
        onCloseRequested: @escaping () -> Void
    ) {
        view = PopupView(
            frame: NSRect(origin: .zero, size: frame.size),
            contentTopInset: contentTopInset,
            columns: columns,
            onCloseRequested: onCloseRequested
        )
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        level = barPopupWindowLevel
        hasShadow = false
        hidesOnDeactivate = false
        colorSpace = .sRGB
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = view
    }
}

package final class PopupView: NSView {
    package static let titleHeight = BarGeometry.titleHeight

    private let contentTopInset: CGFloat
    private let columnCount: Int
    private let onCloseRequested: () -> Void

    private var headingItems: [any BarItem] = []
    private var bodyItem: (any BarItem)?
    private var sectionItems: [any BarItem] = []

    package init(
        frame: NSRect,
        contentTopInset: CGFloat,
        columns: Int,
        onCloseRequested: @escaping () -> Void
    ) {
        self.contentTopInset = max(0, contentTopInset)
        self.columnCount = columns
        self.onCloseRequested = onCloseRequested
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    package func setBarItems(heading: [any BarItem], body: (any BarItem)?, section: [any BarItem]) {
        removeBarItems()
        headingItems = heading
        bodyItem = body
        sectionItems = section
        for item in barItems {
            item.onExtentChanged = { [weak self] in self?.layoutBarItems() }
        }
        layoutBarItems()
    }

    package func removeBarItems() {
        for item in barItems {
            item.onExtentChanged = nil
            if item.isPlaced {
                item.hidden()
                item.removeFromSuperview()
            }
        }
        headingItems = []
        bodyItem = nil
        sectionItems = []
    }

    private var barItems: [any BarItem] {
        [bodyItem].compactMap { $0 } + headingItems + sectionItems
    }

    package var title: PopupTitle? {
        if let bodyTitle = bodyItem?.popupTitle { return bodyTitle }
        let sideTitles = (headingItems + sectionItems).map { $0.popupTitle }
        return sideTitles.compactMap { $0 }.first
    }

    private var contentTopY: CGFloat { bounds.height - contentTopInset }

    private var columnWidth: CGFloat {
        BarGeometry.popupColumnWidth(totalWidth: bounds.width, columns: columnCount)
    }

    private func layoutBarItems() {
        let titleBottom = contentTopY - Self.titleHeight
        var frames: [NSRect?] = []
        if bodyItem != nil {
            frames.append(NSRect(x: 0, y: 0, width: columnWidth, height: contentTopY))
        }
        let leftColumnWidth: CGFloat = bodyItem == nil ? 0 : columnWidth
        frames += BarGeometry.headingFrames(
            extents: headingItems.map(\.extent),
            leftColumnWidth: leftColumnWidth,
            titleBottom: titleBottom,
            sideColumn: columnCount > 1 || bodyItem == nil
        )
        frames += BarGeometry.sectionFrames(
            extents: sectionItems.map(\.extent),
            sideColumnX: leftColumnWidth,
            sideColumnWidth: columnWidth,
            titleBottom: titleBottom
        )
        for (item, frame) in zip(barItems, frames) {
            if let frame {
                item.frame = frame
                if !item.isPlaced {
                    addSubview(item)
                    item.shown()
                }
            } else if item.isPlaced {
                item.hidden()
                item.removeFromSuperview()
            }
        }
    }

    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
    private static let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
        .foregroundColor: NSColor.white,
    ]
    private static let dividerColor = NSColor.white.withAlphaComponent(0.12).cgColor
    private static let backgroundCGColor = NSColor.black.cgColor

    package override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let path = BarGeometry.islandBadgePath(in: bounds)
        context.addPath(path)
        context.setFillColor(Self.backgroundCGColor)
        context.fillPath()

        let titleBottom = contentTopY - Self.titleHeight
        if let title {
            if let icon = NSImage(systemSymbolName: title.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(Self.symbolConfig) {
                icon.draw(in: NSRect(x: 20, y: titleBottom + 11, width: 22, height: 22))
            }
            (title.label as NSString).draw(
                at: NSPoint(x: 50, y: titleBottom + 12),
                withAttributes: Self.titleAttributes
            )
        }
        context.setFillColor(Self.dividerColor)
        context.fill(CGRect(x: 0, y: titleBottom, width: bounds.width, height: 1))
    }

    package override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if contentTopInset > 0, point.y >= bounds.height - contentTopInset {
            onCloseRequested()
            return
        }
        for item in barItems where item.isPlaced && item.frame.contains(point) {
            item.press(.left, at: convert(point, to: item))
            return
        }
    }
}

public enum BarMain: BarHost {
    /// The bar's report: every linked plugin claims its section, and the bar halves' cursors
    /// report. The bar binds no key.
    package static func report(load: ConfigLoad, plugins: PluginTable, settings: [PluginSettings]) -> [ConfigIssue] {
        load.issuesWithPlugins(linked: plugins.map(\.name), settings: settings)
    }

    /// Whether a linked plugin has a bar half: the one thing that gives the bar process something to show.
    package static func hasHalf(in plugins: PluginTable) -> Bool {
        plugins.contains { $0.bar != nil }
    }

    public static func run(configPath: String, plugins: PluginTable) {
        // A bar with no bar half to host shows nothing and watches nothing: it exits here, before the lock,
        // the configuration and NSApplication, so no panel is built and no timer is armed. A launchd job
        // with KeepAlive.SuccessfulExit = false does not restart an exit 0.
        guard hasHalf(in: plugins) else {
            FileHandle.standardError.write(
                Data("[wm] bar: no linked plugin has a bar half; exiting\n".utf8)
            )
            exit(0)
        }
        guard SingleInstance.becomePrimaryIfFree(
            lockPath: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/bar.lock"
        ) else {
            FileHandle.standardError.write(
                Data("[wm] bar already running; exiting\n".utf8)
            )
            exit(0)
        }

        let load = ConfigLoad.open(configPath)
        let barPlugins = plugins.compactMap { entry -> (name: String, plugin: any BarPlugin, settings: PluginSettings)? in
            guard let type = entry.bar else { return nil }
            let settings = load.settings(for: entry.name)
            return (entry.name, type.init(context: BarContext(settings: settings)), settings)
        }
        let issues = ConfigIssueReport.ordered(
            report(load: load, plugins: plugins, settings: barPlugins.map(\.settings))
        )
        for issue in issues {
            FileHandle.standardError.write(Data("[wm] bar config: \(issue)\n".utf8))
        }
        let pairs = barPlugins.map { (name: $0.name, plugin: $0.plugin) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(BarAppDelegate(barPlugins: pairs)) { delegate in
            app.delegate = delegate
            Self.installTerminationCleanup { [weak delegate] in
                delegate?.shutdown()
                exit(0)
            }
            app.run()
        }
    }

    private static var terminationSources: [DispatchSourceSignal] = []

    private static func installTerminationCleanup(_ cleanup: @escaping () -> Void) {
        for sig in [SIGTERM, SIGHUP, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler(handler: cleanup)
            source.resume()
            terminationSources.append(source)
        }
    }
}

final class BarAppDelegate: NSObject, NSApplicationDelegate {
    private let controller: BarController

    init(barPlugins: [(name: String, plugin: any BarPlugin)]) {
        controller = BarController(barPlugins: barPlugins)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func shutdown() {
        controller.stop()
    }
}

