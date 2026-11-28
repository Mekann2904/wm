import AppKit
import CoreGraphics
import Foundation

let barPanelWindowLevel = NSWindow.Level.mainMenu

let barPopupWindowLevel = NSWindow.Level(
    rawValue: NSWindow.Level.statusBar.rawValue + 2
)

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
    private var agentScreenFrames: [[AgentCardFrame]] = []

    private let dnsSwitcher = DnsSwitchController()

    private let dnsLatency = DnsLatencyController()

    private let controllerModeClient = ControllerModeClient()
    private var controllerModeState: ControllerModeViewState = .checking
    private var controllerModePollTimer: Timer?
    private var controllerModeRequestInFlight = false

    private var calendarPopup: CalendarPopupPanel?
    private var displayedMonth = BarCalendarSpec(year: 1970, month: 1)
    private var clickMonitors: [Any] = []
    private var clockScreenFrames: [NSRect] = []
    private var clockWatchTimer: Timer?
    private var wasPressed = false
    private var wasRightPressed = false
    private var suppressOpenUntilRelease = false

    init(config: Config = Config()) {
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
        panels.forEach { $0.panel.orderOut(nil) }
        panels.removeAll()
    }

    private func rebuildPanels() {
        closeCalendarPopup()
        panels.forEach { $0.panel.orderOut(nil) }
        panels.removeAll()
        buildPanels()
        refreshViews()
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
        view.onAgentFramesChanged = { [weak self, weak view] frames in
            self?.storeAgentFrames(frames, of: view, slotIndex: index)
        }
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
            if view.agentSessions != agentSessions { view.agentSessions = agentSessions }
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
        if let hit = Self.agentCardHit(point: point, panels: agentScreenFrames),
            !(calendarPopup?.frame.insetBy(dx: -2, dy: -2).contains(point) ?? false)
        {
            if pressed, !wasPressed {
                fireAgentCardClickAction(sessionIndex: hit.sessionIndex)
            }
            if rightPressed, !wasRightPressed {
                fireAgentCardDismissAction(sessionIndex: hit.sessionIndex)
            }
        }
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

    static func agentCardHit(point: NSPoint, panels: [[AgentCardFrame]]) -> (slot: Int, sessionIndex: Int)? {
        for (slot, frames) in panels.enumerated() {
            for entry in frames where entry.frame.contains(point) {
                return (slot, entry.sessionIndex)
            }
        }
        return nil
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

    private func storeAgentFrames(_ localFrames: [AgentCardFrame], of view: BarPanelView?, slotIndex: Int) {
        while agentScreenFrames.count <= slotIndex {
            agentScreenFrames.append([])
        }
        guard let window = view?.window else {
            agentScreenFrames[slotIndex] = []
            return
        }
        agentScreenFrames[slotIndex] = localFrames.map { entry in
            AgentCardFrame(
                sessionIndex: entry.sessionIndex,
                frame: NSRect(
                    x: window.frame.minX + entry.frame.minX,
                    y: window.frame.minY + entry.frame.minY,
                    width: entry.frame.width,
                    height: entry.frame.height
                )
            )
        }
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
        let size = CalendarPopupPanel.size(
            forScreenWidth: screen.frame.width,
            notchWidth: notchWidth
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
        controllerModeState = .checking
        let popup = CalendarPopupPanel(
            frame: frame,
            month: displayedMonth,
            timeZone: .current,
            contentTopInset: CGFloat(adjustedBand),
            overlayClockText: clockLabel,
            dnsSelection: dnsSwitcher.selection,
            dnsLatency: dnsLatency.milliseconds,
            controllerMode: controllerModeState,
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
            onDnsSelected: { [weak self] provider in
                self?.applyDnsProvider(provider)
            },
            onControllerModeToggle: { [weak self] in
                self?.toggleControllerModeFromPopup()
            },
            onCloseRequested: { [weak self] in self?.closeCalendarPopup() }
        )
        popup.orderFrontRegardless()
        calendarPopup = popup
        startControllerModePolling()
        dnsSwitcher.read { [weak self] selection in
            guard let self, let popup = self.calendarPopup else { return }
            popup.updateDnsSelection(selection)
        }
        dnsLatency.measure { [weak self] results in
            guard let self, let popup = self.calendarPopup else { return }
            popup.updateDnsLatency(results)
        }
    }

    private func applyDnsProvider(_ provider: DnsProvider) {
        dnsSwitcher.apply(provider) { [weak self] selection in
            guard let self, let popup = self.calendarPopup else { return }
            popup.updateDnsSelection(selection)
        }
    }

    private func requestControllerMode(toggle: Bool) {
        guard calendarPopup != nil, !controllerModeRequestInFlight else { return }
        controllerModeRequestInFlight = true
        if toggle {
            calendarPopup?.updateControllerMode(.checking)
        }
        let completion: (ControllerModeViewState) -> Void = { [weak self] state in
            guard let self else { return }
            self.controllerModeRequestInFlight = false
            self.controllerModeState = state
            self.calendarPopup?.updateControllerMode(state)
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
        calendarPopup?.orderOut(nil)
        calendarPopup = nil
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

struct AgentCardFrame: Equatable {
    let sessionIndex: Int
    let frame: NSRect
}

final class BarPanelView: NSView {
    var agentSessions: [CodingAgentSession] = [] {
        didSet { needsDisplay = true }
    }

    var clockLabel: String? {
        didSet {
            let previous = clockHitFrame
            performLayout()
            setNeedsDisplay(BarGeometry.clockDirtyRect(
                previous: previous,
                current: clockHitFrame,
                bounds: bounds
            ))
        }
    }

    var notchDepth: Double = 0 {
        didSet { performLayout(); needsDisplay = true }
    }

    var notchLeftEdge: Double? {
        didSet { needsDisplay = true }
    }

    var onClockClicked: ((NSPoint) -> Void)?
    var onClockFrameChanged: ((NSRect?) -> Void)?
    var onAgentFramesChanged: (([AgentCardFrame]) -> Void)?
    private var lastReportedAgentFrames: [AgentCardFrame] = []

    private var clockHitFrame: NSRect?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        performLayout()
        needsDisplay = true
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
        onClockFrameChanged?(clockHitFrame)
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

        drawAgents()
        drawClock()
    }

    private func drawAgents() {
        let outerGap: CGFloat = 8
        let edgeInset: CGFloat = 9
        let iconWidth: CGFloat = 24
        let iconHeight: CGFloat = 22
        let textGap: CGFloat = 7
        let verticalPad: CGFloat = 8
        let pillInnerPad: CGFloat = 4
        let pillHeight: CGFloat = 14
        let cardWidth: CGFloat = 178
        let cardHeight: CGFloat = 46

        let titleFont = BarStyle.agentTitleFont()
        let detailFont = BarStyle.agentDetailFont()
        let titleTopInset = verticalPad + titleFont.ascender
        let detailBottomInset = verticalPad - detailFont.descender
        let pillCenterInset = detailBottomInset + (detailFont.ascender + detailFont.descender) / 2

        let centerReservationLeft = clockHitFrame?.minX ?? bounds.midX
        let columnRight = min(centerReservationLeft, notchLeftEdge ?? .infinity) - outerGap
        let visible = agentSessions.enumerated().filter { CodingAgentDetection.isCardVisible($0.element) }
        var hitFrames: [AgentCardFrame] = []
        let columnWidth = CGFloat(visible.count) * cardWidth
            + CGFloat(max(visible.count - 1, 0)) * outerGap
        var x = max(columnRight - columnWidth, outerGap)
        let y = (bounds.height - cardHeight) / 2

        for (sessionIndex, session) in visible {
            let frame = NSRect(x: x, y: y, width: cardWidth, height: cardHeight)
            hitFrames.append(AgentCardFrame(sessionIndex: sessionIndex, frame: frame))
            let textX = frame.minX + edgeInset + iconWidth + textGap
            let card = NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2)
            NSColor.white.withAlphaComponent(0.88).setStroke()
            card.lineWidth = 1
            card.stroke()

            let iconFrame = NSRect(
                x: frame.minX + edgeInset,
                y: frame.midY - iconHeight / 2,
                width: iconWidth,
                height: iconHeight
            )
            let embeddedIcon = session.kind == .pi ? BarAssets.piIcon : BarAssets.codexIcon
            if let icon = embeddedIcon {
                NSColor.white.set()
                icon.draw(in: iconFrame)
            } else {
                let symbolConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white, .white]))
                if let icon = NSImage(systemSymbolName: "sparkles", accessibilityDescription: session.kind.rawValue)?
                    .withSymbolConfiguration(symbolConfig) {
                    icon.draw(in: iconFrame)
                }
            }

            let title = session.kind == .pi ? "Pi Agent" : "Codex Agent"
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: NSColor.white,
            ]
            (title as NSString).draw(
                at: NSPoint(x: textX, y: frame.maxY - titleTopInset),
                withAttributes: titleAttributes
            )

            let detail = session.label
            let detailAttributes: [NSAttributedString.Key: Any] = [
                .font: detailFont,
                .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            ]
            (detail as NSString).draw(
                at: NSPoint(x: textX, y: frame.minY + detailBottomInset),
                withAttributes: detailAttributes
            )

            let status = CodingAgentDetection.statusPillText(for: session.state)
            let statusAttributes: [NSAttributedString.Key: Any] = [
                .font: BarStyle.agentStatusFont(),
                .foregroundColor: NSColor.white.withAlphaComponent(1),
            ]
            let statusSize = (status as NSString).size(withAttributes: statusAttributes)
            let statusFrame = NSRect(
                x: frame.maxX - edgeInset - statusSize.width - pillInnerPad * 2,
                y: frame.minY + pillCenterInset - pillHeight / 2,
                width: statusSize.width + pillInnerPad * 2,
                height: pillHeight
            )
            let statusPill = NSBezierPath(roundedRect: statusFrame, xRadius: pillHeight / 2, yRadius: pillHeight / 2)
            NSColor.white.withAlphaComponent(0.18).setFill()
            statusPill.fill()
            (status as NSString).draw(
                at: NSPoint(x: statusFrame.midX - statusSize.width / 2, y: statusFrame.midY - statusSize.height / 2),
                withAttributes: statusAttributes
            )

            x = frame.maxX + outerGap
        }
        if hitFrames != lastReportedAgentFrames {
            lastReportedAgentFrames = hitFrames
            onAgentFramesChanged?(hitFrames)
        }
    }

    private func drawClock() {
        guard let label = clockLabel else { return }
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

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let frame = clockHitFrame, frame.contains(point) {
            onClockClicked?(point)
        }
    }

    override var acceptsFirstResponder: Bool { false }
}

final class CalendarPopupPanel: NSPanel {
    static func size(forScreenWidth screenWidth: CGFloat, notchWidth: CGFloat) -> CGSize {
        CGSize(
            width: BarGeometry.calendarBadgeWidth(screenWidth: screenWidth, notchWidth: notchWidth),
            height: defaultHeight
        )
    }

    static let defaultHeight: CGFloat = 500

    init(
        frame: NSRect,
        month: BarCalendarSpec,
        timeZone: TimeZone,
        contentTopInset: CGFloat,
        overlayClockText: String?,
        dnsSelection: DnsSelection,
        dnsLatency: [DnsProvider: Int?],
        controllerMode: ControllerModeViewState,
        onNavigate: @escaping (Int) -> Void,
        onTodayRequested: @escaping () -> Void,
        onDnsSelected: @escaping (DnsProvider) -> Void,
        onControllerModeToggle: @escaping () -> Void,
        onCloseRequested: @escaping () -> Void
    ) {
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
        contentView = CalendarPopupView(
            frame: NSRect(origin: .zero, size: frame.size),
            month: month,
            timeZone: timeZone,
            contentTopInset: contentTopInset,
            overlayClockText: overlayClockText,
            dnsSelection: dnsSelection,
            dnsLatency: dnsLatency,
            controllerMode: controllerMode,
            onNavigate: onNavigate,
            onTodayRequested: onTodayRequested,
            onDnsSelected: onDnsSelected,
            onControllerModeToggle: onControllerModeToggle,
            onCloseRequested: onCloseRequested
        )
    }

    func redraw(with month: BarCalendarSpec) {
        (contentView as? CalendarPopupView)?.updateMonth(month)
    }

    func updateOverlayClock(_ text: String?) {
        (contentView as? CalendarPopupView)?.updateOverlayClock(text)
    }

    func updateDnsSelection(_ selection: DnsSelection) {
        (contentView as? CalendarPopupView)?.updateDnsSelection(selection)
    }

    func updateDnsLatency(_ results: [DnsProvider: Int?]) {
        (contentView as? CalendarPopupView)?.updateDnsLatency(results)
    }

    func updateControllerMode(_ state: ControllerModeViewState) {
        (contentView as? CalendarPopupView)?.updateControllerMode(state)
    }
}

final class CalendarPopupView: NSView {
    static let titleHeight: CGFloat = 44
    static let clockHeroHeight: CGFloat = 116
    static let headerHeight: CGFloat = 44
    static let weekdayHeight: CGFloat = 30
    static let rowHeight: CGFloat = 42

    static func calendarColumnWidth(totalWidth: CGFloat) -> CGFloat {
        (totalWidth / 2).rounded(.down)
    }
    static var cornerRadius: CGFloat { CalendarPopupBadgeShape.bottomRadius }
    private let contentTopInset: CGFloat
    private var overlayClockText: String?

    private var month: BarCalendarSpec
    private var weeks: [[Int?]] = []
    private let timeZone: TimeZone
    private let onNavigate: (Int) -> Void
    private let onTodayRequested: () -> Void
    private let onDnsSelected: (DnsProvider) -> Void
    private let onControllerModeToggle: () -> Void
    private let onCloseRequested: () -> Void

    private var dnsSelection: DnsSelection
    private var controllerMode: ControllerModeViewState

    private var dnsLatencyMilliseconds: [DnsProvider: Int?]

    enum HitZone: Equatable {
        case prevMonth, nextMonth, todayButton, day(Int)
        case dns(DnsProvider)
        case controllerMode
    }
    private var hitZones: [(HitZone, NSRect)] = []

    init(
        frame: NSRect,
        month: BarCalendarSpec,
        timeZone: TimeZone,
        contentTopInset: CGFloat,
        overlayClockText: String?,
        dnsSelection: DnsSelection,
        dnsLatency: [DnsProvider: Int?],
        controllerMode: ControllerModeViewState,
        onNavigate: @escaping (Int) -> Void,
        onTodayRequested: @escaping () -> Void,
        onDnsSelected: @escaping (DnsProvider) -> Void,
        onControllerModeToggle: @escaping () -> Void,
        onCloseRequested: @escaping () -> Void
    ) {
        self.month = month
        self.timeZone = timeZone
        self.contentTopInset = max(0, contentTopInset)
        self.overlayClockText = overlayClockText
        self.dnsSelection = dnsSelection
        self.dnsLatencyMilliseconds = dnsLatency
        self.controllerMode = controllerMode
        self.onNavigate = onNavigate
        self.onTodayRequested = onTodayRequested
        self.onDnsSelected = onDnsSelected
        self.onControllerModeToggle = onControllerModeToggle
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

    func updateDnsSelection(_ selection: DnsSelection) {
        guard selection != dnsSelection else { return }
        dnsSelection = selection
        needsDisplay = true
    }

    func updateDnsLatency(_ results: [DnsProvider: Int?]) {
        guard results != dnsLatencyMilliseconds else { return }
        dnsLatencyMilliseconds = results
        needsDisplay = true
    }

    func updateControllerMode(_ state: ControllerModeViewState) {
        guard state != controllerMode else { return }
        controllerMode = state
        needsDisplay = true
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

    private var leftColumnWidth: CGFloat { Self.calendarColumnWidth(totalWidth: bounds.width) }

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

        let dnsTitleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        if let icon = NSImage(systemSymbolName: "network", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig) {
            icon.draw(in: NSRect(x: leftColumnWidth + 20, y: titleBottom + 11, width: 22, height: 22))
        }
        ("DNS" as NSString).draw(
            at: NSPoint(x: leftColumnWidth + 50, y: titleBottom + 12),
            withAttributes: dnsTitleAttributes
        )

        let dimmed = dnsSelection == .pending
        let cardWidth = leftColumnWidth - 32
        let cardHeight: CGFloat = 48
        let cardGap: CGFloat = 10
        let cardTop = titleBottom - 14
        for (index, provider) in DnsProvider.allCases.enumerated() {
            let frame = NSRect(
                x: leftColumnWidth + 16,
                y: cardTop - cardHeight - CGFloat(index) * (cardHeight + cardGap),
                width: cardWidth,
                height: cardHeight
            )
            let active = dnsSelection == .provider(provider)
            let card = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
            NSColor.white.withAlphaComponent((active ? 0.12 : 0.06) * (dimmed ? 0.5 : 1)).setFill()
            card.fill()
            NSColor.white.withAlphaComponent((active ? 0.85 : 0.30) * (dimmed ? 0.5 : 1)).setStroke()
            card.lineWidth = 1
            card.stroke()
            let cardTitleAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent((active ? 1 : 0.85) * (dimmed ? 0.5 : 1)),
            ]
            let iconFrame = NSRect(x: frame.minX + 14, y: frame.midY - 9, width: 18, height: 18)
            switch provider {
            case .cloudflare:
                BarAssets.cloudflareIcon?.draw(in: iconFrame)
            case .google:
                BarAssets.googleIcon?.draw(in: iconFrame)
            case .dhcp:
                let routerConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
                NSImage(systemSymbolName: "wifi.router", accessibilityDescription: nil)?
                    .withSymbolConfiguration(routerConfig)?
                    .draw(in: iconFrame)
            }
            (provider.rawValue as NSString).draw(
                at: NSPoint(x: frame.minX + 40, y: frame.midY - 8),
                withAttributes: cardTitleAttributes
            )
            let latencyText: String
            if let sample = dnsLatencyMilliseconds[provider] {
                latencyText = sample.map { "\($0) ms" } ?? "—"
            } else {
                latencyText = "…"
            }
            let latencyAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.7 * (dimmed ? 0.5 : 1)),
            ]
            let latencySize = (latencyText as NSString).size(withAttributes: latencyAttributes)
            (latencyText as NSString).draw(
                at: NSPoint(
                    x: frame.maxX - 16 - latencySize.width,
                    y: frame.midY - latencySize.height / 2
                ),
                withAttributes: latencyAttributes
            )
            zones.append((.dns(provider), frame))
        }

        let controllerFrame = Self.controllerModeCardFrame(
            leftColumnWidth: leftColumnWidth,
            cardTop: cardTop,
            providerCount: DnsProvider.allCases.count
        )
        let controllerCard = NSBezierPath(roundedRect: controllerFrame, xRadius: 8, yRadius: 8)
        let modeIsSteam = controllerMode == .steam
        NSColor.white.withAlphaComponent(modeIsSteam ? 0.12 : 0.06).setFill()
        controllerCard.fill()
        NSColor.white.withAlphaComponent(controllerMode == .unavailable ? 0.2 : 0.5).setStroke()
        controllerCard.lineWidth = 1
        controllerCard.stroke()
        let controllerTitleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(controllerMode == .unavailable ? 0.58 : 0.95),
        ]
        let controllerDetailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.58),
        ]
        (controllerMode.title as NSString).draw(
            at: NSPoint(x: controllerFrame.minX + 14, y: controllerFrame.maxY - 25),
            withAttributes: controllerTitleAttributes
        )
        (controllerMode.detail as NSString).draw(
            at: NSPoint(x: controllerFrame.minX + 14, y: controllerFrame.minY + 11),
            withAttributes: controllerDetailAttributes
        )
        zones.append((.controllerMode, controllerFrame))
        hitZones = zones
    }

    static func controllerModeCardFrame(
        leftColumnWidth: CGFloat,
        cardTop: CGFloat,
        providerCount: Int
    ) -> NSRect {
        let dnsCardHeight: CGFloat = 48
        let dnsCardGap: CGFloat = 10
        let lastDNSCardBottom = cardTop - dnsCardHeight
            - CGFloat(max(0, providerCount - 1)) * (dnsCardHeight + dnsCardGap)
        let controlHeight: CGFloat = 58
        return NSRect(
            x: leftColumnWidth + 16,
            y: lastDNSCardBottom - 14 - controlHeight,
            width: leftColumnWidth - 32,
            height: controlHeight
        )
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
        for (zone, frame) in hitZones where frame.contains(point) {
            switch zone {
            case .prevMonth: onNavigate(-1)
            case .nextMonth: onNavigate(1)
            case .todayButton:
                onTodayRequested()
            case .day:
                break
            case .dns(let provider):
                onDnsSelected(provider)
            case .controllerMode:
                onControllerModeToggle()
            }
        }
    }
}

enum BarMain {
    static func run(configPath: String) {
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
        for issue in load.issues {
            FileHandle.standardError.write(Data("[mac-overflow-overview] bar config: \(issue)\n".utf8))
        }
        let config = load.config

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(BarAppDelegate(config: config)) { delegate in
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

    init(config: Config) {
        controller = BarController(config: config)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func shutdown() {
        controller.stop()
    }
}

