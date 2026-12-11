import AppKit
import Foundation

// The panel's members where its callers found them before the panel became one object.
// Every forwarder goes when its caller moves to the controller or to the region's port.
extension Engine {
    var panelEnabled: Bool {
        get { panelController.panelEnabled }
    }

    func panelMonitor() -> MonitorInfo? {
        return panelController.panelMonitor()
    }

    func panelDisplay(for record: WindowRecord) -> MonitorInfo? {
        return panelController.panelDisplay(for: record)
    }

    func openPanelDisplay() -> MonitorInfo? {
        return panelController.openPanelDisplay()
    }

    func panelReservedWidth(for monitor: MonitorInfo) -> Double {
        return panelController.panelReservedWidth(for: monitor)
    }

    func panelReservesWidth(on monitor: MonitorInfo) -> Bool {
        return panelController.panelReservesWidth(on: monitor)
    }

    func panelShownFrame(for monitor: MonitorInfo) -> Box {
        return panelController.panelShownFrame(for: monitor)
    }

    static func panelEffectiveWidth(
        workAreaWidth: Double,
        fraction: Double,
        absolute: Double
    ) -> Double {
        return PanelController.panelEffectiveWidth(workAreaWidth: workAreaWidth, fraction: fraction, absolute: absolute)
    }

    func panelWidth(for monitor: MonitorInfo) -> Double {
        return panelController.panelWidth(for: monitor)
    }

    static func panelFrame(workArea: Box, outerGap: Double, width: Double) -> Box {
        return PanelController.panelFrame(workArea: workArea, outerGap: outerGap, width: width)
    }

    func panelFrame(for monitor: MonitorInfo) -> Box {
        return panelController.panelFrame(for: monitor)
    }

    static func slideCoverRegion(workArea: Box, dockLeftEdge: Double?) -> Box {
        return PanelController.slideCoverRegion(workArea: workArea, dockLeftEdge: dockLeftEdge)
    }

    func slideCoverRegion(for monitor: MonitorInfo) -> Box {
        return panelController.slideCoverRegion(for: monitor)
    }

    static func panelRecordMatches(
        record: WindowRecord,
        bundleIdentifier: String,
        ownerName: String
    ) -> Bool {
        return PanelController.panelRecordMatches(record: record, bundleIdentifier: bundleIdentifier, ownerName: ownerName)
    }

    static func panelTitleMatches(title: String, titleContains: String) -> Bool {
        return PanelController.panelTitleMatches(title: title, titleContains: titleContains)
    }

    static func panelAppMatches(record: WindowRecord, title: String, app: Config.PanelAppConfig) -> Bool {
        return PanelController.panelAppMatches(record: record, title: title, app: app)
    }

    public func isPanelWindow(_ id: WindowId) -> Bool {
        return panelController.isPanelWindow(id)
    }

    func reservedRegionMonitor(on monitor: MonitorId) -> MonitorId? {
        return panelController.reservedRegionMonitor(on: monitor)
    }

    func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        return panelController.reservedRegionMonitor(window: window, at: point)
    }

    func panelSelectedWindow() -> WindowId? {
        return panelController.panelSelectedWindow()
    }

    static var panelTitleGraceSeconds: Double {
        get { PanelController.panelTitleGraceSeconds }
    }

    static func panelSlot(
        record: WindowRecord,
        title: String,
        apps: [Config.PanelAppConfig],
        occupied: Set<Int>
    ) -> Int? {
        return PanelController.panelSlot(record: record, title: title, apps: apps, occupied: occupied)
    }

    func panelSlot(for record: WindowRecord) -> Int? {
        return panelController.panelSlot(for: record)
    }

    func matchesPanelApp(_ record: WindowRecord) -> Bool {
        return panelController.matchesPanelApp(record)
    }

    func canAdoptPanel(_ record: WindowRecord, locations: WindowLocations? = nil) -> Bool {
        return panelController.canAdoptPanel(record, locations: locations)
    }

    static func frameSitsAtDock(frame: Box, dock: Box) -> Bool {
        return PanelController.frameSitsAtDock(frame: frame, dock: dock)
    }

    static func panelBackgroundClaim(
        parked: Bool,
        atDock: Bool,
        titleMarked: Bool,
        launchPending: Bool
    ) -> Bool {
        return PanelController.panelBackgroundClaim(parked: parked, atDock: atDock, titleMarked: titleMarked, launchPending: launchPending)
    }

    func panelClaimEligible(_ record: WindowRecord) -> Bool {
        return panelController.panelClaimEligible(record)
    }

    func canBackgroundAdoptPanel(_ record: WindowRecord, locations: WindowLocations? = nil) -> Bool {
        return panelController.canBackgroundAdoptPanel(record, locations: locations)
    }

    func adoptPanelWindowsIfVacant(explicit: Bool = false, locations provided: WindowLocations? = nil) -> Bool {
        return panelController.adoptPanelWindowsIfVacant(explicit: explicit, locations: provided)
    }

    func adoptPanel(_ record: WindowRecord) -> Bool {
        return panelController.adoptPanel(record)
    }

    func panelWantsTitleDecision(_ record: WindowRecord, titleKnown: Bool) -> Bool {
        return panelController.panelWantsTitleDecision(record, titleKnown: titleKnown)
    }

    func schedulePanelDecisionDeadline(_ id: WindowId) {
        panelController.schedulePanelDecisionDeadline(id)
    }

    func panelTitleCompleted(_ id: WindowId) {
        panelController.panelTitleCompleted(id)
    }

    func ensurePanelWindow(explicit: Bool = true) -> Bool {
        return panelController.ensurePanelWindow(explicit: explicit)
    }

    func launchPanelApp(slot: Int) -> Bool {
        return panelController.launchPanelApp(slot: slot)
    }

    static func openPanelProcess(_ message: String, _ arguments: [String]) throws {
        try PanelController.openPanelProcess(message, arguments)
    }

    public static func panelAppRunning(_ bundleIdentifier: String) -> Bool {
        return PanelController.panelAppRunning(bundleIdentifier)
    }

    public func setPanel(_ action: PanelAction) -> Bool {
        return panelController.setPanel(action)
    }

    public func cyclePanel(_ delta: Int) {
        panelController.cyclePanel(delta)
    }

    func showPanelFrames(on monitor: MonitorInfo? = nil) {
        panelController.showPanelFrames(on: monitor)
    }

    public func setPanelMaximize(on: Bool) {
        panelController.setPanelMaximize(on: on)
    }

    public func togglePanelMaximize() {
        panelController.togglePanelMaximize()
    }

    static func clampedPanelWidth(_ width: Double, workAreaWidth: Double) -> Double {
        return PanelController.clampedPanelWidth(width, workAreaWidth: workAreaWidth)
    }

    static func panelWidthFromBoundaryDelta(
        _ delta: Double,
        currentWidth: Double,
        workAreaWidth: Double
    ) -> Double {
        return PanelController.panelWidthFromBoundaryDelta(delta, currentWidth: currentWidth, workAreaWidth: workAreaWidth)
    }

    func previewPanelBoundaryResize(delta: Double, monitor: MonitorInfo) {
        panelController.previewPanelBoundaryResize(delta: delta, monitor: monitor)
    }

    func applyPanelBoundaryResize(delta: Double, monitor: MonitorInfo) {
        panelController.applyPanelBoundaryResize(delta: delta, monitor: monitor)
    }

    func previewPanelUserResize(_ id: WindowId) {
        panelController.previewPanelUserResize(id)
    }

    func applyPanelUserResize(_ id: WindowId) {
        panelController.applyPanelUserResize(id)
    }

    func snapPanelBackToDock() {
        panelController.snapPanelBackToDock()
    }

    func sweepDeadPanelWindows(alive: [WindowId: Box]? = nil) {
        panelController.sweepDeadPanelWindows(alive: alive)
    }

    func panelWindowDestroyed(_ id: WindowId) {
        panelController.panelWindowDestroyed(id)
    }

    func schedulePanelRefill(slot: Int) {
        panelController.schedulePanelRefill(slot: slot)
    }

    func panelRefillDueNow() {
        panelController.panelRefillDueNow()
    }

    func panelRecoverySweep(now: CFTimeInterval) {
        panelController.panelRecoverySweep(now: now)
    }

    func resetPanelCloseBudgetOnRestore(wasOpen: Bool) {
        panelController.resetPanelCloseBudgetOnRestore(wasOpen: wasOpen)
    }

    func clearPanel() {
        panelController.clearPanel()
    }

    func reconcilePanelSlots() {
        panelController.reconcilePanelSlots()
    }

    static var panelDestroyGrace: CFTimeInterval {
        get { PanelController.panelDestroyGrace }
    }

    static func panelRefillDelay(appRunning: Bool) -> CFTimeInterval {
        return PanelController.panelRefillDelay(appRunning: appRunning)
    }

    static var panelRecoveryTimeout: CFTimeInterval {
        get { PanelController.panelRecoveryTimeout }
    }

    static var panelCloseBudget: Int {
        get { PanelController.panelCloseBudget }
    }

    static var panelCloseSettle: CFTimeInterval {
        get { PanelController.panelCloseSettle }
    }

    func panelWindowDied(_ id: WindowId) {
        panelController.panelWindowDied(id)
    }

    func panelLog(_ message: String) {
        panelController.panelLog(message)
    }

    var panel: PanelState? {
        get { panelController.panel }
        set { panelController.panel = newValue }
    }

    var panelMonitorID: MonitorId? {
        get { panelController.panelMonitorID }
        set { panelController.panelMonitorID = newValue }
    }

    var panelLaunchPending: Bool {
        get { panelController.panelLaunchPending }
        set { panelController.panelLaunchPending = newValue }
    }

    var panelContentSince: CFAbsoluteTime? {
        get { panelController.panelContentSince }
        set { panelController.panelContentSince = newValue }
    }

    var pendingPanelDecision: Set<WindowId> {
        get { panelController.pendingPanelDecision }
        set { panelController.pendingPanelDecision = newValue }
    }

    var panelLastLaunchAt: [Int: CFAbsoluteTime] {
        get { panelController.panelLastLaunchAt }
        set { panelController.panelLastLaunchAt = newValue }
    }

    var panelLaunch: (String, [String]) throws -> Void {
        get { panelController.panelLaunch }
        set { panelController.panelLaunch = newValue }
    }

    var panelAppIsRunning: (String) -> Bool {
        get { panelController.panelAppIsRunning }
        set { panelController.panelAppIsRunning = newValue }
    }

    var panelCloseStreak: [Int: PanelCloseStreak] {
        get { panelController.panelCloseStreak }
        set { panelController.panelCloseStreak = newValue }
    }

    var panelLoss: [WindowId: PanelLoss] {
        get { panelController.panelLoss }
        set { panelController.panelLoss = newValue }
    }

    var panelRefillDelayOverride: CFTimeInterval? {
        get { panelController.panelRefillDelayOverride }
        set { panelController.panelRefillDelayOverride = newValue }
    }

    var panelRefillWork: DispatchWorkItem? {
        get { panelController.panelRefillWork }
        set { panelController.panelRefillWork = newValue }
    }

    var panelLaunchAttempts: Int {
        get { panelController.panelLaunchAttempts }
        set { panelController.panelLaunchAttempts = newValue }
    }

    var panelWidthsByDisplay: [DisplayIdentity: Double] {
        get { panelController.panelWidthsByDisplay }
        set { panelController.panelWidthsByDisplay = newValue }
    }

    var panelMaximized: Bool {
        get { panelController.panelMaximized }
        set { panelController.panelMaximized = newValue }
    }

    var pendingPanelAdoption: WindowId? {
        get { panelController.pendingPanelAdoption }
        set { panelController.pendingPanelAdoption = newValue }
    }

    var panelChanged: Observers { panelController.panelChanged }
}
