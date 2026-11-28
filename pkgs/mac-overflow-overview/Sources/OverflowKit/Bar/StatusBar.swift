import AppKit
import CoreGraphics
import Foundation

let barPanelWindowLevel = NSWindow.Level.mainMenu

let barPopupWindowLevel = NSWindow.Level(
    rawValue: NSWindow.Level.statusBar.rawValue + 2
)

struct BarItemPlacement {
    let item: any BarItem
    let frame: NSRect
}

extension BarItem {
    var isPlaced: Bool { superview != nil }
}

final class BarController {
    private var panels: [(panel: NSPanel, view: BarPanelView)] = []
    private var screenObserver: NSObjectProtocol?
    private var tint: WallpaperTintController?
    private var wallpaperTick = 0

    private var clockLabel: String?
    private var clockTimer: Timer?

    private let agentMonitor: CodingAgentMonitor
    private var agentSessions: [CodingAgentSession] = []
    private var dismissedTriagePids: Set<Int32> = []

    private let dnsSwitcher = DnsSwitchController()

    private let dnsLatency = DnsLatencyController()

    private let controllerModeClient = ControllerModeClient()
    private var controllerModeState: ControllerModeViewState = .checking
    private var controllerModePollTimer: Timer?
    private var controllerModeRequestInFlight = false
    private var dnsSection: DnsSectionItem?
    private var controllerCard: ControllerCardItem?

    private var calendarPopup: CalendarPopupPanel?
    private var displayedMonth = BarCalendarSpec(year: 1970, month: 1)
    private var clickMonitors: [Any] = []
    private var clockScreenFrames: [NSRect] = []
    private var clockWatchTimer: Timer?
    private var wasPressed = false
    private var wasRightPressed = false
    private var suppressOpenUntilRelease = false
    private let barPlugins: [(name: String, plugin: any BarPlugin)]

    init(config: Config = Config(), barPlugins: [(name: String, plugin: any BarPlugin)] = []) {
        self.barPlugins = barPlugins
        agentMonitor = CodingAgentMonitor(remoteHosts: config.bar.remoteAgentHosts)
        tint = WallpaperTintController(config: config)
        tint?.onChange = { [weak self] solid in
            self?.setWallpaperSolidBlack(solid)
        }
    }

    func start() {
        agentMonitor.onChange = { [weak self] sessions in
            self?.publishAgentSessions(sessions)
        }
        agentMonitor.start()
        rebuildPanels()
        startPlugins()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildPanels()
        }

        refreshClockNow()
        armNextClockTick()
        startClockWatch()
        installClickDismissMonitors()
    }

    func stop() {
        stopPlugins()
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        screenObserver = nil
        clockTimer?.invalidate()
        clockTimer = nil
        agentMonitor.stop()
        clockWatchTimer?.invalidate()
        clockWatchTimer = nil
        removeClickDismissMonitors()
        closeCalendarPopup()
        releasePanels()
    }

    func startPlugins() {
        for entry in barPlugins {
            entry.plugin.start()
        }
    }

    func stopPlugins() {
        for entry in barPlugins.reversed() {
            entry.plugin.stop()
        }
    }

    private func rebuildPanels() {
        closeCalendarPopup()
        releasePanels()
        buildPanels()
        refreshViews()
    }

    private func releasePanels() {
        panels.forEach {
            $0.view.removeLeadingItems()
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
        let topInsets = shown.map { Double($0.screen.safeAreaInsets.top) }
        let deepest = topInsets.max() ?? 0
        for (index, candidate) in shown.enumerated() {
            let screen = candidate.screen
            let barFrame = BarGeometry.barFrame(screenFrame: screen.frame)
            let panel = Self.makeBarPanel(initialFrame: barFrame)
            let view = BarPanelView(frame: NSRect(origin: .zero, size: barFrame.size))
            view.notchDepth = BarGeometry.isNotchedScreen(
                topInset: index < topInsets.count ? topInsets[index] : 0,
                deepestScreenTopInset: deepest
            ) ? (topInsets[index]) : 0
            view.notchLeftEdge = screen.auxiliaryTopLeftArea
                .map { Double($0.maxX - screen.frame.minX) }
            wirePanelView(view, slotIndex: index)
            view.setLeadingItems(makeItems(for: .leading))
            panel.contentView = view
            panel.setFrame(barFrame, display: false)
            panel.orderFrontRegardless()
            panels.append((panel, view))
        }
    }

    func wirePanelView(_ view: BarPanelView, slotIndex index: Int) {
        view.onClockClicked = { [weak self, weak view] _ in
            guard let self, let view else { return }
            self.calendarPopup != nil ? self.closeCalendarPopup() : self.openCalendarPopup(aroundView: view)
        }
        view.onClockFrameChanged = { [weak self, weak view] localFrame in
            self?.storeClockFrame(localFrame, of: view, slotIndex: index)
        }
    }

    func makeItems(for slot: BarSlot) -> [any BarItem] {
        let own: [any BarItem]
        switch slot {
        case .leading:
            let cards = AgentCardsItem()
            cards.sessions = agentSessions
            cards.onPress = { [weak self] sessionIndex, button in
                guard let self else { return }
                switch button {
                case .left: self.fireAgentCardClickAction(sessionIndex: sessionIndex)
                case .right: self.fireAgentCardDismissAction(sessionIndex: sessionIndex)
                }
            }
            own = [cards]
        case .heading:
            own = [DnsHeadingItem()]
        case .section:
            let dns = DnsSectionItem()
            dns.selection = dnsSwitcher.selection
            dns.latency = dnsLatency.milliseconds
            dns.onSelected = { [weak self] in self?.applyDnsProvider($0) }
            let controller = ControllerCardItem()
            controller.mode = controllerModeState
            controller.onToggle = { [weak self] in self?.toggleControllerModeFromPopup() }
            dnsSection = dns
            controllerCard = controller
            own = [dns, controller]
        }
        return own + barPlugins.compactMap { $0.plugin.makeItem(for: slot) }
    }

    private var agentCardItems: [AgentCardsItem] {
        panels.flatMap { $0.view.leadingItems }.compactMap { $0 as? AgentCardsItem }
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    private func refreshViews() {
        for (_, view) in panels {
            if view.clockLabel != clockLabel { view.clockLabel = clockLabel }
        }
        for item in agentCardItems where item.sessions != agentSessions {
            item.sessions = agentSessions
        }
    }

    private func publishAgentSessions(_ sessions: [CodingAgentSession]) {
        for session in sessions where session.state != .needsTriage {
            dismissedTriagePids.remove(session.pid)
        }
        agentSessions = sessions.filter {
            !($0.state == .needsTriage && dismissedTriagePids.contains($0.pid))
        }
        refreshViews()
    }

    private func refreshClockNow() {
        clockLabel = BarFormat.clock(Date())
        refreshViews()
        calendarPopup?.updateOverlayClock(clockLabel)
        tint?.evaluateDesktopIfChanged()
        wallpaperTick += 1
        if WallpaperTint.shouldReassert(tickCount: wallpaperTick) {
            tint?.reassert()
        }
    }

    private func setWallpaperSolidBlack(_ solid: Bool) {
        for (_, view) in panels {
            view.wallpaperSolidBlack = solid
        }
    }

    private func armNextClockTick() {
        let now = Date()
        let nanos = Double(Calendar.current.component(.nanosecond, from: now)) / 1_000_000_000
        let delay = max(0.05, 1 - nanos + 0.02)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.refreshClockNow()
            self?.armNextClockTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    static let clockWatchInterval: TimeInterval = 0.05

    private func startClockWatch() {
        clockWatchTimer?.invalidate()
        clockWatchTimer = Timer.scheduledTimer(withTimeInterval: Self.clockWatchInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.stepClockWatch()
        }
        RunLoop.main.add(clockWatchTimer!, forMode: .common)
    }

    private func stepClockWatch() {
        let buttons = NSEvent.pressedMouseButtons
        let pressed = buttons & (1 << 0) != 0
        let rightPressed = buttons & (1 << 1) != 0
        defer {
            wasPressed = pressed
            wasRightPressed = rightPressed
        }
        if !pressed {
            suppressOpenUntilRelease = false
            guard rightPressed else { return }
        }
        let point = NSEvent.mouseLocation
        Self.forwardPresses(
            leftEdge: pressed && !wasPressed,
            rightEdge: rightPressed && !wasRightPressed,
            at: point,
            panels: leadingPlacementsOnScreen(),
            popupFrame: calendarPopup?.frame
        )
        guard pressed else { return }
        let slotIndex = Self.clockSlotIndex(containing: point, frames: clockScreenFrames)
        let inClockSlot = slotIndex != nil
        if let popup = calendarPopup, !inClockSlot,
            !popup.frame.insetBy(dx: -2, dy: -2).contains(point)
        {
            closeCalendarPopup()
        }
        if !wasPressed, inClockSlot {
            if calendarPopup == nil {
                if !suppressOpenUntilRelease, let index = slotIndex, panels.indices.contains(index) {
                    suppressOpenUntilRelease = true
                    openCalendarPopup(aroundView: panels[index].view)
                }
            } else if let popup = calendarPopup, !popup.frame.insetBy(dx: -2, dy: -2).contains(point) {
                closeCalendarPopup()
            }
        }
    }

    static func clockSlotIndex(containing point: NSPoint, frames: [NSRect]) -> Int? {
        frames.firstIndex { $0 != .zero && $0.contains(point) }
    }

    static func forwardPresses(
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

    private func leadingPlacementsOnScreen() -> [[BarItemPlacement]] {
        panels.map { entry in
            guard let window = entry.view.window else { return [] }
            let origin = window.frame.origin
            return entry.view.leadingItems.compactMap { item in
                guard item.isPlaced else { return nil }
                return BarItemPlacement(item: item, frame: item.frame.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
    }

    private func fireAgentCardClickAction(sessionIndex: Int) {
        guard agentSessions.indices.contains(sessionIndex) else { return }
        switch CodingAgentDetection.cardClickAction(for: agentSessions[sessionIndex]) {
        case .openWorkdir(let cwd):
            KittyJump.launchWorkdir(cwd: cwd)
        case .focusLocalWindow(let pid):
            KittyJump.focusWindow(pid: pid)
        case .launchRemoteShell(let host):
            KittyJump.launchRemoteShell(host: host)
        case .dismissTriage:
            break
        case nil:
            break
        }
    }

    private func fireAgentCardDismissAction(sessionIndex: Int) {
        guard agentSessions.indices.contains(sessionIndex) else { return }
        guard case .dismissTriage(let pid)? = CodingAgentDetection.cardDismissAction(for: agentSessions[sessionIndex])
        else { return }
        dismissedTriagePids.insert(pid)
        agentSessions = agentSessions.filter { !($0.state == .needsTriage && $0.pid == pid) }
        refreshViews()
        agentMonitor.dismissTriage(pid: pid)
    }

    private func storeClockFrame(_ localFrame: NSRect?, of view: BarPanelView?, slotIndex: Int) {
        while clockScreenFrames.count <= slotIndex {
            clockScreenFrames.append(.zero)
        }
        guard let localFrame, let window = view?.window else {
            clockScreenFrames[slotIndex] = .zero
            return
        }
        clockScreenFrames[slotIndex] = NSRect(
            x: window.frame.minX + localFrame.minX,
            y: window.frame.minY + localFrame.minY,
            width: localFrame.width,
            height: localFrame.height
        )
    }

    private func openCalendarPopup(aroundView view: BarPanelView) {
        if calendarPopup != nil { return }
        guard let window = view.window else { return }
        let now = Date()
        let comps = Calendar.current.dateComponents([.year, .month], from: now)
        displayedMonth = BarCalendarSpec(
            year: comps.year ?? 1970,
            month: comps.month ?? 1
        )
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(window.frame.origin) })
            ?? window.screen ?? NSScreen.screens.first {
            showCalendarPopup(below: window.frame, screen: screen)
        }
    }

    static func currentNotchWidth(screen: NSScreen) -> Double {
        let screenWidth = Double(screen.frame.width)
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var bandWindows: [(x: Double, width: Double)] = []
        for window in list {
            guard let layer = window["kCGWindowLayer"] as? Int, layer == 24 || layer == 25 else { continue }
            guard let bounds = window["kCGWindowBounds"] as? [String: Any],
                let x = bounds["X"] as? Double,
                bounds["Y"] is Double,
                let width = bounds["Width"] as? Double,
                let height = bounds["Height"] as? Double,
                height <= 60, height > 0
            else { continue }
            bandWindows.append((x: x - Double(screen.frame.origin.x), width: width))
        }
        return BarGeometry.estimateNotchWidth(
            screenWidth: screenWidth,
            menuBarBandWindows: bandWindows
        )
    }

    private func showCalendarPopup(below barFrame: NSRect, screen: NSScreen) {
        closeCalendarPopupKeepWatch()
        let notchWidth = Self.currentNotchWidth(screen: screen)
        controllerModeState = .checking
        let headingItems = makeItems(for: .heading)
        let sectionItems = makeItems(for: .section)
        let columns = BarGeometry.popupColumns(
            extents: sectionItems.map(\.extent),
            titleBottom: CalendarPopupPanel.titleBottom
        )
        let size = CalendarPopupPanel.size(
            forScreenWidth: screen.frame.width,
            notchWidth: notchWidth,
            columns: columns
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
        let popup = CalendarPopupPanel(
            frame: frame,
            month: displayedMonth,
            timeZone: .current,
            contentTopInset: CGFloat(adjustedBand),
            overlayClockText: clockLabel,
            columns: columns,
            onNavigate: { [weak self] delta in
                guard let self else { return }
                self.displayedMonth = BarCalendar.offset(self.displayedMonth, byMonths: delta, timeZone: .current)
                self.calendarPopup?.redraw(with: self.displayedMonth)
            },
            onTodayRequested: { [weak self] in
                guard let self else { return }
                let comps = Calendar.current.dateComponents([.year, .month], from: Date())
                self.displayedMonth = BarCalendarSpec(
                    year: comps.year ?? self.displayedMonth.year,
                    month: comps.month ?? self.displayedMonth.month
                )
                self.calendarPopup?.redraw(with: self.displayedMonth)
            },
            onCloseRequested: { [weak self] in self?.closeCalendarPopup() }
        )
        popup.view.setBarItems(heading: headingItems, section: sectionItems)
        popup.orderFrontRegardless()
        calendarPopup = popup
        startControllerModePolling()
        dnsSwitcher.read { [weak self] selection in
            self?.dnsSection?.selection = selection
        }
        dnsLatency.measure { [weak self] results in
            self?.dnsSection?.latency = results
        }
    }

    private func applyDnsProvider(_ provider: DnsProvider) {
        dnsSwitcher.apply(provider) { [weak self] selection in
            self?.dnsSection?.selection = selection
        }
    }

    private func requestControllerMode(toggle: Bool) {
        guard calendarPopup != nil, !controllerModeRequestInFlight else { return }
        controllerModeRequestInFlight = true
        if toggle {
            controllerCard?.mode = .checking
        }
        let completion: (ControllerModeViewState) -> Void = { [weak self] state in
            guard let self else { return }
            self.controllerModeRequestInFlight = false
            self.controllerModeState = state
            self.controllerCard?.mode = state
        }
        if toggle {
            controllerModeClient.toggle(completion: completion)
        } else {
            controllerModeClient.status(completion: completion)
        }
    }

    private func toggleControllerModeFromPopup() {
        requestControllerMode(toggle: true)
    }

    private func startControllerModePolling() {
        controllerModePollTimer?.invalidate()
        requestControllerMode(toggle: false)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.requestControllerMode(toggle: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        controllerModePollTimer = timer
    }

    private func closeCalendarPopupKeepWatch() {
        controllerModePollTimer?.invalidate()
        controllerModePollTimer = nil
        calendarPopup?.view.removeBarItems()
        calendarPopup?.orderOut(nil)
        calendarPopup = nil
        dnsSection = nil
        controllerCard = nil
    }

    private func closeCalendarPopup() {
        if NSEvent.pressedMouseButtons & (1 << 0) != 0 {
            suppressOpenUntilRelease = true
        }
        closeCalendarPopupKeepWatch()
    }

    private func installClickDismissMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitors.append(NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.dismissPopupsForOutsideClick()
        } as Any)
        clickMonitors.append(NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.dismissPopupsForOutsideClick()
            return event
        } as Any)
    }

    private func dismissPopupsForOutsideClick() {
        let point = NSEvent.mouseLocation
        if Self.clockSlotIndex(containing: point, frames: clockScreenFrames) != nil { return }
        if let calendarPopup, !calendarPopup.frame.insetBy(dx: -2, dy: -2).contains(point) {
            closeCalendarPopup()
        }
    }

    private func removeClickDismissMonitors() {
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        clickMonitors.removeAll()
    }
}

final class BarPanelView: NSView {
    private(set) var leadingItems: [any BarItem] = []

    var clockLabel: String? {
        didSet {
            let previous = clockHitFrame
            performLayout()
            clockView.label = clockLabel
            setNeedsDisplay(BarGeometry.clockDirtyRect(
                previous: previous,
                current: clockHitFrame,
                bounds: bounds
            ))
        }
    }

    var notchDepth: Double = 0 {
        didSet {
            clockView.notchDepth = notchDepth
            needsDisplay = true
        }
    }

    var notchLeftEdge: Double? {
        didSet {
            performLayout()
            needsDisplay = true
        }
    }

    var onClockClicked: ((NSPoint) -> Void)?
    var onClockFrameChanged: ((NSRect?) -> Void)?

    private let clockView = BarClockView()
    private var clockHitFrame: NSRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(clockView)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        performLayout()
        needsDisplay = true
    }

    func setLeadingItems(_ items: [any BarItem]) {
        removeLeadingItems()
        leadingItems = items
        for item in items {
            item.onExtentChanged = { [weak self] in self?.layoutLeadingItems() }
        }
        layoutLeadingItems()
    }

    func removeLeadingItems() {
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
        let font = BarStyle.statusFont()

        if let label = clockLabel {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: BarStyle.textColor(alpha: BarStyle.textAlpha),
            ]
            let size = (label as NSString).size(withAttributes: attributes)
            let slotWidth = BarGeometry.clockSlotWidth(textWidth: ceil(size.width))
            clockHitFrame = NSRect(x: bounds.midX - slotWidth / 2, y: 0, width: slotWidth, height: bounds.height)
        } else {
            clockHitFrame = nil
        }
        clockView.frame = clockHitFrame ?? .zero
        clockView.isHidden = clockLabel == nil
        layoutLeadingItems()
        onClockFrameChanged?(clockHitFrame)
    }

    private func layoutLeadingItems() {
        let frames = BarGeometry.leadingFrames(
            extents: leadingItems.map(\.extent),
            clockMinX: clockHitFrame?.minX,
            notchLeftEdge: notchLeftEdge,
            bounds: bounds
        )
        for (item, frame) in zip(leadingItems, frames) {
            if let frame {
                item.frame = frame
                if !item.isPlaced {
                    addSubview(item, positioned: .below, relativeTo: clockView)
                    item.shown()
                }
            } else {
                unplace(item)
            }
        }
    }

    var wallpaperSolidBlack = false {
        didSet {
            guard oldValue != wallpaperSolidBlack else { return }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.setFillColor(
            NSColor.black.withAlphaComponent(
                CGFloat(BarStyle.backgroundAlpha(solidBlackWallpaper: wallpaperSolidBlack))
            ).cgColor
        )
        context.fill(bounds)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let frame = clockHitFrame, frame.contains(point) {
            onClockClicked?(point)
        }
    }

    override var acceptsFirstResponder: Bool { false }
}

final class BarClockView: NSView {
    var label: String? {
        didSet { needsDisplay = true }
    }

    var notchDepth: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let label else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: BarStyle.statusFont(),
            .foregroundColor: BarStyle.textColor(alpha: BarStyle.textAlpha),
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        let topInset = BarGeometry.clockTextTopInset(
            barHeight: Double(bounds.height),
            textHeight: Double(ceil(size.height)),
            notchDepth: notchDepth
        )
        let usableHeight = bounds.height - CGFloat(topInset)
        (label as NSString).draw(
            at: NSPoint(
                x: bounds.midX - size.width / 2,
                y: usableHeight / 2 - size.height / 2
            ),
            withAttributes: attributes
        )
    }
}

final class CalendarPopupPanel: NSPanel {
    static func size(forScreenWidth screenWidth: CGFloat, notchWidth: CGFloat, columns: Int) -> CGSize {
        CGSize(
            width: BarGeometry.calendarBadgeWidth(screenWidth: screenWidth, notchWidth: notchWidth, columns: columns),
            height: defaultHeight
        )
    }

    static let defaultHeight: CGFloat = 500
    static var titleBottom: CGFloat { defaultHeight - CalendarPopupView.titleHeight }

    let view: CalendarPopupView

    init(
        frame: NSRect,
        month: BarCalendarSpec,
        timeZone: TimeZone,
        contentTopInset: CGFloat,
        overlayClockText: String?,
        columns: Int,
        onNavigate: @escaping (Int) -> Void,
        onTodayRequested: @escaping () -> Void,
        onCloseRequested: @escaping () -> Void
    ) {
        view = CalendarPopupView(
            frame: NSRect(origin: .zero, size: frame.size),
            month: month,
            timeZone: timeZone,
            contentTopInset: contentTopInset,
            overlayClockText: overlayClockText,
            columns: columns,
            onNavigate: onNavigate,
            onTodayRequested: onTodayRequested,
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
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = view
    }

    func redraw(with month: BarCalendarSpec) {
        view.updateMonth(month)
    }

    func updateOverlayClock(_ text: String?) {
        view.updateOverlayClock(text)
    }
}

final class CalendarPopupView: NSView {
    static let titleHeight: CGFloat = 44
    static let clockHeroHeight: CGFloat = 116
    static let headerHeight: CGFloat = 44
    static let weekdayHeight: CGFloat = 30
    static let rowHeight: CGFloat = 42

    static var cornerRadius: CGFloat { CalendarPopupBadgeShape.bottomRadius }
    private let contentTopInset: CGFloat
    private let columnCount: Int
    private var overlayClockText: String?

    private var month: BarCalendarSpec
    private var weeks: [[Int?]] = []
    private let timeZone: TimeZone
    private let onNavigate: (Int) -> Void
    private let onTodayRequested: () -> Void
    private let onCloseRequested: () -> Void

    enum HitZone: Equatable {
        case prevMonth, nextMonth, todayButton, day(Int)
    }
    private var hitZones: [(HitZone, NSRect)] = []

    private var headingItems: [any BarItem] = []
    private var sectionItems: [any BarItem] = []

    init(
        frame: NSRect,
        month: BarCalendarSpec,
        timeZone: TimeZone,
        contentTopInset: CGFloat,
        overlayClockText: String?,
        columns: Int,
        onNavigate: @escaping (Int) -> Void,
        onTodayRequested: @escaping () -> Void,
        onCloseRequested: @escaping () -> Void
    ) {
        self.month = month
        self.timeZone = timeZone
        self.contentTopInset = max(0, contentTopInset)
        self.overlayClockText = overlayClockText
        self.columnCount = columns
        self.onNavigate = onNavigate
        self.onTodayRequested = onTodayRequested
        self.onCloseRequested = onCloseRequested
        super.init(frame: frame)
        computeGrid()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateMonth(_ newMonth: BarCalendarSpec) {
        month = newMonth
        computeGrid()
        needsDisplay = true
    }

    func updateOverlayClock(_ text: String?) {
        guard text != overlayClockText else { return }
        overlayClockText = text
        needsDisplay = true
    }

    func setBarItems(heading: [any BarItem], section: [any BarItem]) {
        removeBarItems()
        headingItems = heading
        sectionItems = section
        for item in barItems {
            item.onExtentChanged = { [weak self] in self?.layoutBarItems() }
        }
        layoutBarItems()
    }

    func removeBarItems() {
        for item in barItems {
            item.onExtentChanged = nil
            if item.isPlaced {
                item.hidden()
                item.removeFromSuperview()
            }
        }
        headingItems = []
        sectionItems = []
    }

    private var barItems: [any BarItem] { headingItems + sectionItems }

    private func layoutBarItems() {
        let titleBottom = contentTopY - Self.titleHeight
        let frames = BarGeometry.headingFrames(
            extents: headingItems.map(\.extent),
            leftColumnWidth: leftColumnWidth,
            titleBottom: titleBottom,
            sideColumn: columnCount > 1
        ) + BarGeometry.sectionFrames(
            extents: sectionItems.map(\.extent),
            leftColumnWidth: leftColumnWidth,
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

    private func computeGrid() {
        weeks = BarCalendar.monthGrid(month, timeZone: timeZone)
    }

    private var contentTopY: CGFloat { bounds.height - contentTopInset }
    private var calendarTopY: CGFloat {
        contentTopY - Self.titleHeight - Self.clockHeroHeight
    }
    private var gridTop: CGFloat {
        calendarTopY - Self.headerHeight - Self.weekdayHeight
    }
    private var gridBottomPadding: CGFloat { 16 }

    private var columns: CGFloat { 7 }

    private var leftColumnWidth: CGFloat {
        BarGeometry.calendarColumnWidth(totalWidth: bounds.width, columns: columnCount)
    }

    private func cellFrame(row: Int, column: Int) -> NSRect {
        let usableWidth = leftColumnWidth - Self.paddingH * 2
        let cellWidth = usableWidth / columns
        let weekCount = max(1, CGFloat(weeks.count))
        let availableHeight = gridTop - gridBottomPadding
        let cellHeight = min(Self.rowHeight, availableHeight / weekCount)
        return NSRect(
            x: Self.paddingH + CGFloat(column) * cellWidth,
            y: gridTop - CGFloat(row + 1) * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
    }

    private static let paddingH: CGFloat = 18

    private func isToday(_ day: Int) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let now = calendar.dateComponents([.year, .month, .day], from: Date())
        return now.year == month.year && now.month == month.month && now.day == day
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let path = BarGeometry.islandBadgePath(in: bounds)
        context.addPath(path)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()

        let popupFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: popupFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ]
        let mutedAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.52),
        ]

        let titleBottom = contentTopY - Self.titleHeight
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
        if let icon = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig) {
            icon.draw(in: NSRect(x: 20, y: titleBottom + 11, width: 22, height: 22))
        }
        let calendarTitleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        ("Calendar" as NSString).draw(
            at: NSPoint(x: 50, y: titleBottom + 12),
            withAttributes: calendarTitleAttributes
        )
        context.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        context.fill(CGRect(x: 0, y: titleBottom, width: bounds.width, height: 1))

        let now = Date()
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = timeZone
        timeFormatter.dateFormat = "HH:mm"
        let heroTime = timeFormatter.string(from: now)
        let heroAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 62, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        let heroSize = (heroTime as NSString).size(withAttributes: heroAttributes)
        let heroTop = titleBottom
        (heroTime as NSString).draw(
            at: NSPoint(x: leftColumnWidth / 2 - heroSize.width / 2, y: heroTop - 76),
            withAttributes: heroAttributes
        )
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = "EEEE, MMMM d, yyyy"
        let longDate = dateFormatter.string(from: now)
        let dateAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.82),
        ]
        let dateSize = (longDate as NSString).size(withAttributes: dateAttributes)
        (longDate as NSString).draw(
            at: NSPoint(x: leftColumnWidth / 2 - dateSize.width / 2, y: heroTop - 99),
            withAttributes: dateAttributes
        )
        context.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        context.fill(CGRect(x: 16, y: calendarTopY, width: leftColumnWidth - 32, height: 1))

        var zones: [(HitZone, NSRect)] = []
        let headerBottom = calendarTopY - Self.headerHeight
        var titleComponents = DateComponents()
        titleComponents.year = month.year
        titleComponents.month = month.month
        titleComponents.day = 1
        var titleCalendar = Calendar(identifier: .gregorian)
        titleCalendar.timeZone = timeZone
        let monthFormatter = DateFormatter()
        monthFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthFormatter.timeZone = timeZone
        monthFormatter.dateFormat = "MMMM yyyy"
        let title = titleCalendar.date(from: titleComponents).map(monthFormatter.string) ?? BarCalendar.monthTitle(month)
        (title as NSString).draw(
            at: NSPoint(x: 20, y: headerBottom + 13),
            withAttributes: textAttributes
        )

        let today = "Today"
        let todaySize = (today as NSString).size(withAttributes: mutedAttributes)
        let todayFrame = NSRect(x: leftColumnWidth - 138, y: headerBottom, width: 56, height: Self.headerHeight)
        (today as NSString).draw(
            at: NSPoint(x: todayFrame.midX - todaySize.width / 2, y: headerBottom + 14),
            withAttributes: mutedAttributes
        )
        zones.append((.todayButton, todayFrame))

        ("‹" as NSString).draw(at: NSPoint(x: leftColumnWidth - 68, y: headerBottom + 14), withAttributes: textAttributes)
        zones.append((.prevMonth, NSRect(x: leftColumnWidth - 82, y: headerBottom, width: 38, height: Self.headerHeight)))
        ("›" as NSString).draw(at: NSPoint(x: leftColumnWidth - 30, y: headerBottom + 14), withAttributes: textAttributes)
        zones.append((.nextMonth, NSRect(x: leftColumnWidth - 44, y: headerBottom, width: 38, height: Self.headerHeight)))

        let weekdays = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
        for (column, symbol) in weekdays.enumerated() {
            let size = (symbol as NSString).size(withAttributes: mutedAttributes)
            let frame = cellHeaderFrame(column: column)
            (symbol as NSString).draw(
                at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                withAttributes: mutedAttributes
            )
        }

        let flatDays = weeks.flatMap { $0 }
        let leadingCount = flatDays.firstIndex(where: { $0 != nil }) ?? 0
        let currentDayCount = flatDays.compactMap { $0 }.count
        let previousMonth = BarCalendar.offset(month, byMonths: -1, timeZone: timeZone)
        let previousDayCount = BarCalendar.monthGrid(previousMonth, timeZone: timeZone)
            .flatMap { $0 }.compactMap { $0 }.count

        for (row, week) in weeks.enumerated() {
            for (column, day) in week.enumerated() {
                let frame = cellFrame(row: row, column: column)
                let flatIndex = row * 7 + column
                guard let day else {
                    let adjacentDay = flatIndex < leadingCount
                        ? previousDayCount - leadingCount + flatIndex + 1
                        : flatIndex - leadingCount - currentDayCount + 1
                    let label = "\(adjacentDay)"
                    let size = (label as NSString).size(withAttributes: mutedAttributes)
                    (label as NSString).draw(
                        at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                        withAttributes: mutedAttributes
                    )
                    continue
                }
                let attributes = isToday(day)
                    ? [
                        NSAttributedString.Key.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
                        .foregroundColor: NSColor.black,
                    ] as [NSAttributedString.Key: Any]
                    : textAttributes
                let size = ("\(day)" as NSString).size(withAttributes: attributes)
                if isToday(day) {
                    let circle = NSBezierPath(
                        ovalIn: NSRect(x: frame.midX - 11, y: frame.midY - 11, width: 22, height: 22)
                    )
                    NSColor.white.withAlphaComponent(0.92).setFill()
                    circle.fill()
                }
                ("\(day)" as NSString).draw(
                    at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                    withAttributes: attributes
                )
                zones.append((.day(day), frame))
            }
        }

        hitZones = zones
    }

    private func cellHeaderFrame(column: Int) -> NSRect {
        let usableWidth = leftColumnWidth - Self.paddingH * 2
        let cellWidth = usableWidth / columns
        let y = calendarTopY - Self.headerHeight - Self.weekdayHeight
        return NSRect(x: Self.paddingH + CGFloat(column) * cellWidth, y: y, width: cellWidth, height: Self.weekdayHeight)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if contentTopInset > 0, point.y >= bounds.height - contentTopInset {
            onCloseRequested()
            return
        }
        for item in barItems where item.isPlaced && item.frame.contains(point) {
            item.press(.left, at: convert(point, to: item))
            return
        }
        for (zone, frame) in hitZones where frame.contains(point) {
            switch zone {
            case .prevMonth: onNavigate(-1)
            case .nextMonth: onNavigate(1)
            case .todayButton:
                onTodayRequested()
            case .day:
                break
            }
        }
    }
}

enum BarMain {
    static func configIssues(
        load: ConfigLoad,
        plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)],
        settings: [PluginSettings]
    ) -> [ConfigIssue] {
        load.issues + load.unclaimedSections(plugins: plugins.map(\.name)) + settings.flatMap(\.report)
    }

    static func run(
        configPath: String,
        plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) {
        guard SingleInstance.becomePrimaryIfFree(
            lockPath: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/bar.lock"
        ) else {
            FileHandle.standardError.write(
                Data("[mac-overflow-overview] bar already running; exiting\n".utf8)
            )
            exit(0)
        }

        var load = ConfigLoad()
        do {
            load = try Config.load(path: configPath)
        } catch {
            let issue = ConfigIssue(line: 0, section: "root", message: "cannot read the config file: \(error); using defaults")
            load = ConfigLoad(issues: [issue])
        }
        let barPlugins = plugins.compactMap { entry -> (name: String, plugin: any BarPlugin, settings: PluginSettings)? in
            guard let type = entry.bar else { return nil }
            let settings = load.settings(for: entry.name)
            return (entry.name, type.init(context: BarContext(settings: settings)), settings)
        }
        let issues = ConfigIssueReport.ordered(
            configIssues(load: load, plugins: plugins, settings: barPlugins.map(\.settings))
        )
        for issue in issues {
            FileHandle.standardError.write(Data("[mac-overflow-overview] bar config: \(issue)\n".utf8))
        }
        let config = load.config
        let pairs = barPlugins.map { (name: $0.name, plugin: $0.plugin) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(BarAppDelegate(config: config, barPlugins: pairs)) { delegate in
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

    init(config: Config, barPlugins: [(name: String, plugin: any BarPlugin)]) {
        controller = BarController(config: config, barPlugins: barPlugins)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func shutdown() {
        controller.stop()
    }
}

