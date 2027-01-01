import Foundation
import WmCore

package final class Engine {
    public let catalog: WindowCatalog
    public let applier: FrameApplier
    public let store: WorkspaceStore
    package var activeSpaceID: Int?
    package var spaceOfDisplay: [MonitorId: Int] = [:] {
        didSet { visibleSpaceIDs = Set(spaceOfDisplay.values) }
    }
    /// The managed Space UUID each display last reported, so a changed ManagedSpaceID for the
    /// same Space is a rename rather than a Space switch.
    package var spaceUUIDOfDisplay: [MonitorId: String] = [:]
    private(set) var visibleSpaceIDs: Set<Int> = []
    package var spaceContexts: [SpaceContextKey: SpaceContextBox] = [:] {
        didSet {
            hibernatedWindowIDs = spaceContexts.values.reduce(into: []) { $0.formUnion($1.windowIDs) }
            sortedSpaceContextKeys = spaceContexts.keys.sorted {
                ($0.display.value, $0.space) < ($1.display.value, $1.space)
            }
        }
    }
    package private(set) var hibernatedWindowIDs: Set<WindowId> = []
    private(set) var sortedSpaceContextKeys: [SpaceContextKey] = []
    var contextGenerations: [MonitorId: UInt64] = [:]
    var spaceTrackingStarted = false
    package var spaceChangeConfirmTimer: Timer?
    var listedSpaceIDs: Set<Int> = []
    var pendingSpaceSnapshot: SpaceSight.Snapshot?
    package var suspendedDisplays = SuspendedDisplays()
    package let parker = Parker()
    public internal(set) var config: Config {
        didSet { visibleColumnsCacheRouting = -1 }
    }
    package var transitionExtension: (any TransitionExtension)?
    /// The machine's pictures: the overview's cards and the desktop picture a plugin asks the host for.
    package let pictures: any PicturePort
    /// The overview's outlet, taken by `claim(overview:)` alone and let go by `release(overview:)`.
    package var overlay: (any OverviewPresenting)?
    /// The source the overview's claim answered; it ends with the claim.
    package var overviewClaim: (any OverviewClaim)?
    private var askingOverlay = false
    package var decorationPorts: [WindowDecorationObserver] = []
    package weak var input: (any InputExtensionClaiming)?

    package lazy var focusArbiter = FocusArbiter(engine: self)
    /// The ports the engine asks: what it reads and what it asks of an application's windows.
    package let ports: KernelPorts
    /// The hop comes first: the record is the engine's state, and the controller's closure runs
    /// on the application's lane. (Dec 18)
    package lazy var focusController = FocusController(ports: ports) { [weak self] record in
        DispatchQueue.main.async {
            guard let self, record.isTiled else { return }
            self.raiseFloatersAboveTiled(after: record)
        }
    }
    package let changes = WindowChangeInterpreter()
    /// Where a dragged window would land, for the plugins that asked to hear it.
    package let dropTargets = ObserversOf<DropTarget?>()
    /// A body that re-enters the preview path must not report inside its own report.
    var reportingDropTarget = false
    package lazy var stateWriter = StateWriter()
    var lastPersistedFingerprint: PersistFingerprint?

    package struct PinnedPlacement {
        package var monitor: MonitorId
        package var frame: Box
        var graftedFrom: DisplayIdentity?

        package init(monitor: MonitorId, frame: Box) {
            self.monitor = monitor
            self.frame = frame
        }

    }
    package var pinnedPlacements: [WindowId: PinnedPlacement] = [:]

    package var titleReads: [WindowId: TitleRead] = [:]
    var pendingMissedAdoptions: Set<WindowId> = []
    var reconcile = ReconcileCoalescer()
    /// The kernel's answers to the owner of its region.
    package lazy var regionSource = KernelRegionSource(engine: self)
    /// The kernel's door to the owner of its region; every question passes `ask`. The region
    /// is vacant until a plugin claims it during its construction.
    package let regionAsks = RegionAsks(owner: VacantRegion())
    /// The region's owner, asked through the door.
    package var region: RegionAsks { regionAsks }
    /// How many answers of the region's owner the kernel is inside.
    package var askingRegion = 0
    /// What the owner asked of the kernel from inside an answer; run once the outermost ends.
    package var queuedRegionEffects = QueuedRegionEffects()
    /// Tells its observers the reserved region or its windows changed.
    package let regionChanged = Observers()
    /// Every command a request may name; the daemon fills it once from the installed plugins.
    package let chords = PluginChords()
    package let pins = LayoutPins()
    package let optionTaps = PluginTaps()
    package let holds = PluginHolds()
    package var pluginBeingServed: String?
    package var layoutExtension: (any LayoutExtension)?

    package let appliedBoxes = FlatWindowMap<Box>()
    package var lastApplied: [WindowId: Box] {
        get { appliedBoxes.toDictionary() }
        set { appliedBoxes.replaceAll(from: newValue) }
    }
    var lastGlideFrameAt: [MonitorId: CFTimeInterval] = [:]

    package var gaveUpWrites: Set<WindowId> = [] {
        didSet { updateSuccessReportDemand() }
    }

    /// The windows a park resized whose slide snapshot is due once their resize is written: a
    /// capture before that reads the window at its old size.
    package var snapshotWarms: Set<WindowId> = [] {
        didSet { updateSuccessReportDemand() }
    }
    private var hasTrackedWriteFailures = false

    private func updateSuccessReportDemand() {
        applier.setNeedsSuccessReport(hasTrackedWriteFailures || !gaveUpWrites.isEmpty || !snapshotWarms.isEmpty)
    }

    package var nativeFullscreenProbes: Set<WindowId> = []
    package var nativeFullscreenBlindPids: Set<pid_t> = []

    public package(set) var focusedWindowID: WindowId? {
        didSet { if oldValue != focusedWindowID { noteDecoration(.changed) } }
    }

    public internal(set) var overviewOpenMonitorID: MonitorId?

    package var visibleColumnsByDisplay: [DisplayIdentity: Int] = [:] {
        didSet {
            if !suppressVisibleColumnsInvalidation {
                visibleColumnsCacheRouting = -1
            }
        }
    }
    private var suppressVisibleColumnsInvalidation = false
    private var visibleColumnsCacheRouting = -1
    private var visibleColumnsCache: [(id: MonitorId, count: Int)] = []

    package func setVisibleColumns(_ count: Int, for monitor: MonitorInfo) {
        let clamped = max(count, 1)
        suppressVisibleColumnsInvalidation = true
        visibleColumnsByDisplay[monitor.display] = count
        suppressVisibleColumnsInvalidation = false
        let routing = store.workspaceRouting()
        if visibleColumnsCacheRouting == routing {
            for i in 0..<visibleColumnsCache.count {
                if visibleColumnsCache[i].id == monitor.id {
                    visibleColumnsCache[i].count = clamped
                    return
                }
            }
        }
        visibleColumnsCacheRouting = -1
    }

    /// The reserved region's width per display: what its owner last set, and what the state file
    /// holds under the names `panelWidthsByDisplay` and `panelWidth` it had before the region
    /// had an owner. The kernel keeps the value and reads none of it: the owner says what a
    /// missing width means.
    package var regionWidthsByDisplay: [DisplayIdentity: Double] = [:]

    private func rebuildVisibleColumnsCache() {
        visibleColumnsCache.removeAll(keepingCapacity: true)
        let defaultCount = max(config.visibleColumns, 1)
        let hasOverrides = !visibleColumnsByDisplay.isEmpty
        for monitor in store.monitors {
            let count = hasOverrides
                ? max(visibleColumnsByDisplay[monitor.display] ?? config.visibleColumns, 1)
                : defaultCount
            visibleColumnsCache.append((monitor.id, count))
        }
        visibleColumnsCacheRouting = store.workspaceRouting()
    }

    package func visibleColumns(for display: DisplayIdentity?) -> Int {
        max(display.flatMap { visibleColumnsByDisplay[$0] } ?? config.visibleColumns, 1)
    }

    package func visibleColumns(on monitor: MonitorId?) -> Int {
        guard let monitor else { return max(config.visibleColumns, 1) }
        if visibleColumnsCacheRouting != store.workspaceRouting() {
            rebuildVisibleColumnsCache()
        }
        for entry in visibleColumnsCache {
            if entry.id == monitor { return entry.count }
        }
        return max(config.visibleColumns, 1)
    }

    func modelPolicy(for display: DisplayIdentity?) -> LayoutPolicy {
        LayoutPolicy(visibleColumns: visibleColumns(for: display))
    }

    package func modelPolicy(on monitor: MonitorId? = nil) -> LayoutPolicy {
        LayoutPolicy(visibleColumns: visibleColumns(on: monitor))
    }

    package func setDisplayedPage(_ page: DisplayedPage?, on monitor: MonitorId, index: Int) {
        guard let workspace = store.workspace(monitorID: monitor, index: index) else { return }
        workspace.state.displayedPage = page
        Model.normalizeDisplayedPage(&workspace.state, policy: modelPolicy(on: monitor))
    }

    func pruneGroupsKeepingThePage(
        _ workspace: Workspace,
        monitor: MonitorInfo,
        index: Int,
        policy: LayoutPolicy
    ) {
        let hadPage = workspace.state.displayedPage != nil
        Model.pruneGroups(&workspace.state, policy: policy)
        if let page = workspace.state.displayedPage,
            page.columnCount < min(workspace.state.columns.count, policy.visibleColumns),
            let column = workspace.state.columns.firstIndex(where: { $0.contains(page.anchorWindow) })
        {
            setDisplayedPage(
                Model.pageForColumn(
                    workspace.state,
                    policy: policy,
                    column: column,
                    direction: 0
                ),
                on: monitor.id,
                index: index
            )
            return
        }
        guard hadPage, workspace.state.displayedPage == nil else { return }
        let columns = workspace.state.columns
        if workspace.state.pageGroups.isEmpty, !columns.isEmpty, !catalog.hasSizeConstraints(in: columns) {
            let tilingWidth = tilingArea(for: monitor).width
            let count = columns.count
            let visible = policy.visibleColumns
            let pageColumns = min(count, visible)
            let gap = max(config.innerGap, 0)
            let gapFraction = tilingWidth > 0 ? gap / tilingWidth : 0
            let fraction = pageColumns <= 1
                ? 1.0
                : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
            let colWidth = tilingWidth * fraction
            let stride = colWidth + gap
            let viewport = workspace.state.viewport
            let epsilon = 1e-6
            let minEdge = viewport + epsilon
            let maxEdge = viewport + tilingWidth - epsilon
            var firstHit = -1
            var hitCount = 0
            for c in 0..<count where !columns[c].isEmpty {
                let cx = Double(c) * stride
                if cx + colWidth > minEdge && cx < maxEdge {
                    if hitCount == 0 { firstHit = c }
                    hitCount += 1
                }
            }
            let page: DisplayedPage? = hitCount >= visible
                ? DisplayedPage(anchorWindow: columns[firstHit][0], columnCount: visible)
                : nil
            workspace.state.displayedPage = page
            Model.normalizeDisplayedPage(&workspace.state, policy: policy)
            return
        }
        setDisplayedPage(
            Model.pageAtViewport(
                workspace.state,
                policy: policy,
                geometry: layoutGeometry(workspace.state, monitor: monitor),
                viewport: workspace.state.viewport,
                areaWidth: tilingArea(for: monitor).width,
                direction: 0
            ),
            on: monitor.id,
            index: index
        )
    }

    private var reconcileTimer: Timer?
    package struct LaunchProbe: Equatable {
        let generation: UInt64
        var attempt: Int

        package init(generation: UInt64, attempt: Int) {
            self.generation = generation
            self.attempt = attempt
        }

    }
    package var launchProbes: [pid_t: LaunchProbe] = [:]
    /// The windows a notification or an answer found minimized. One is off-screen for as long as it
    /// is minimized, so the inactive workspaces do not ask its application again until it is
    /// un-minimized or a listing shows it (Dec 18).
    package var minimizedConfirmed: Set<WindowId> = []
    /// The windows an off-screen episode asked about once and the application said were not
    /// minimized: they are off-screen for a reason the flag cannot clear (a hidden application, an
    /// ordered-out window), so nothing asks or rewrites them until a listing shows them or a
    /// minimize notice comes.
    package var offScreenChecked: Set<WindowId> = []
    /// The is-minimized asks and the un-minimize notices of a window, counted (Dec 19). An answer
    /// confirms the window only while the count is the one at its ask: one that lands after the
    /// window was un-minimized confirms nothing.
    package var minimizedNotices: [WindowId: UInt64] = [:]
    var nextLaunchProbeGeneration: UInt64 = 1
    private let publicationSequence = LayoutGenerationSequence()
    var publicationCoordinator: LayoutPublicationCoordinator!

    var lastInputActivityAt: CFAbsoluteTime? {
        var newest: CFAbsoluteTime?
        for work in displayWork.values {
            guard let at = work.lastInputActivityAt else { continue }
            newest = max(newest ?? at, at)
        }
        return newest
    }
    package private(set) var inputSerial: UInt64 = 0

    func noteFocusInput(on monitor: MonitorId) {
        inputSerial &+= 1
        work(on: monitor).lastInputSerial = inputSerial
    }

    package let layoutBoxes = FlatWindowMap<Box>()
    private var cachedLayoutBoxesDict: [WindowId: Box]?
    package var lastLayoutBoxes: [WindowId: Box] {
        get {
            if let cached = cachedLayoutBoxesDict { return cached }
            let dict = layoutBoxes.toDictionary()
            cachedLayoutBoxesDict = dict
            return dict
        }
        set {
            layoutBoxes.replaceAll(from: newValue)
            cachedLayoutBoxesDict = newValue
        }
    }
    var lastPublishedViewport: [MonitorId: Double] = [:]
    package private(set) var layoutGeneration: UInt = 0
    package var frameEvidenceVersion: UInt = 0
    /// The layout boxes of the last follow-mouse probe, rebuilt when its key changes. Only the
    /// boxes are memoised: a float's frame moves with no layout change and no frame-evidence
    /// bump, so it is read on every event.
    package var followMouseMemo: (key: EngineFocusSupport.FollowMouseKey, boxes: [(id: WindowId, box: Box)])?
    package var followMouseProbe: (point: Point, key: EngineFocusSupport.FollowMouseKey)?
    var followMouseBlocker: (key: EngineFocusSupport.FollowMouseKey, target: WindowId, surface: ScreenSurface, at: CFAbsoluteTime)?
    /// How long a popup that blocked follow-mouse is trusted without asking the window server again.
    package static let followMouseBlockerTTL: CFAbsoluteTime = 0.1
    var followMouseBails = FollowMouseBails()
    private var lastLayoutBoxOwners: [MonitorId: Set<WindowId>] = [:]
    var lastLayoutBoxOrder: [MonitorId: [WindowId]] = [:]
    var batchScratch: [FrameApplier.BatchWrite] = []
    var observeAppsScratch: [pid_t: [WindowId]] = [:]
    var observeSinglePidScratch: [WindowId] = []
    let fastLocationsScratch = FlatWindowMap<(monitor: MonitorId, index: Int)>()
    var sortedCatalogIDsCache: (version: UInt64, ids: [WindowId]) = (UInt64.max, [])

    func notePublishedBoxes(_ boxes: [WindowId: Box], for monitor: MonitorInfo) {
        let previous = lastLayoutBoxOwners[monitor.id]
        let sameKeys = previous.map { prev in
            prev.count == boxes.count && prev.allSatisfy { boxes[$0] != nil }
        } ?? false
        if !sameKeys {
            let published = Set(boxes.keys)
            if !published.isEmpty {
                var overlappingMonitors: [MonitorId] = []
                for (id, owned) in lastLayoutBoxOwners where id != monitor.id {
                    if !owned.isEmpty && !owned.isDisjoint(with: published) {
                        overlappingMonitors.append(id)
                    }
                }
                for id in overlappingMonitors {
                    lastLayoutBoxOwners[id]?.subtract(published)
                    lastLayoutBoxOrder[id] = nil
                }
            }
            if let previous {
                for id in previous where boxes[id] == nil {
                    layoutBoxes.removeValue(forKey: id)
                }
            }
            lastLayoutBoxOwners[monitor.id] = published
            lastLayoutBoxOrder[monitor.id] = nil
        }
        var changed = !sameKeys
        for (id, box) in boxes {
            if layoutBoxes.updateValue(box, forKey: id) != box {
                changed = true
            }
        }
        if changed {
            cachedLayoutBoxesDict = nil
            layoutGeneration &+= 1
            noteDecoration(.changed)
        }
    }

    func notePublishedColumnOrder(
        _ order: [WindowId],
        orderMatched: Bool,
        boxesChanged: Bool,
        for monitor: MonitorInfo
    ) {
        var changed = boxesChanged
        if !orderMatched {
            let previous = lastLayoutBoxOwners[monitor.id]
            let published = Set(order)
            let sameKeys = previous.map { $0 == published } ?? false
            if !sameKeys {
                changed = true
                if !published.isEmpty {
                    var overlappingMonitors: [MonitorId] = []
                    for (id, owned) in lastLayoutBoxOwners where id != monitor.id {
                        if !owned.isEmpty && !owned.isDisjoint(with: published) {
                            overlappingMonitors.append(id)
                        }
                    }
                    for id in overlappingMonitors {
                        lastLayoutBoxOwners[id]?.subtract(published)
                        lastLayoutBoxOrder[id] = nil
                    }
                }
                if let previous {
                    for id in previous where !published.contains(id) {
                        layoutBoxes.removeValue(forKey: id)
                    }
                }
                lastLayoutBoxOwners[monitor.id] = published
            }
            lastLayoutBoxOrder[monitor.id] = order
        }
        if changed {
            cachedLayoutBoxesDict = nil
            layoutGeneration &+= 1
            noteDecoration(.changed)
        }
    }

    func discardPublishedBoxes(on monitor: MonitorId) {
        for id in lastLayoutBoxOwners.removeValue(forKey: monitor) ?? [] {
            layoutBoxes.removeValue(forKey: id)
        }
        lastLayoutBoxOrder[monitor] = nil
        cachedLayoutBoxesDict = nil
        layoutGeneration &+= 1
        noteDecoration(.changed)
    }

    /// The windows the kernel wants a picture of while the overview is open, and the ones whose first
    /// picture the machine refused at this open; the overview's reads answer from them.
    var wantedPictures: Set<WindowId> = []
    var refusedPictures: Set<WindowId> = []
    package struct DeferredIntake {
        package var adoptions: [WindowId] = []
        package var parks: [(MonitorId, workspaceID: Int)] = []
        package var prunes: Set<MonitorId> = []
        var reveals: Set<MonitorId> = []
        var floaterRaises: Set<WindowId> = []
        package var tilingModeRestores: [WindowId: TilingMode] = [:]
        package var floatingRestores: [WindowId: StatePersistence.FloatingDisposition] = [:]
        package var createdPlacements: [WindowId: ContextEpoch] = [:]
        package var regionClaims: [WindowId] = []
        /// The windows the region's owner waits for the title of, and the deadline that ends
        /// each wait.
        package var regionHolds: Set<WindowId> = []
        var regionHoldDeadlines: [WindowId: AnyObject] = [:]
    }

    /// Whether the region's owner still waits for `id`'s title; the kernel holds the window out
    /// of its layout until the wait ends.
    package func regionHolds(_ id: WindowId) -> Bool {
        deferred.regionHolds.contains(id)
    }
    package var deferred = DeferredIntake()
    var floaterRaiseCoalescer = StackingPass.Coalescer()
    /// Whether an untracked system prompt window may currently sit at layer 0 on screen.
    /// Cleared after a clean stacking pass finds none, and re-armed on launches, unknown
    /// activations, creations, wakes, or Space switches so tiled focuses with no floaters
    /// skip unnecessary `onScreenWindowList()` WindowServer stalls.
    package var mayHaveUnownedSystemPrompt = true
    /// True while `fullReconcileBody` is running `region.settle` right after a fresh catalog scan,
    /// allowing `KernelRegionSource.windowServerFrames` to reuse the fresh scan's window list
    /// instead of issuing a duplicate main-thread `CGWindowListCopyWindowInfo` call.
    var settleUsesFreshCatalogScan = false
    package var displayWork: [MonitorId: DisplayWork] = [:]
    package var lastCrossWorkspaceAt: [MonitorId: CFAbsoluteTime] = [:]
    #if DEBUG
    var commitDepth = 0
    package var auditCount = 0
    package static var auditObserver: ((CommitPoint, AuditReport) -> Void)?
    /// How many times a placement was asked for by a walk over the workspaces (a suite reads it).
    package var assignmentWalks = 0
    /// How many times the floating placements were gathered (a suite reads it).
    package var placementWalks = 0
    /// How many layouts were computed (a suite reads it).
    package var layoutWalks = 0
    #endif

    package let clock: () -> CFAbsoluteTime
    /// Monotonic time for the transition deadlines: the wall clock can jump.
    let uptime: () -> TimeInterval
    let deadlines: DeadlineScheduler
    package var transitionDeadlineTimer: AnyObject?
    /// A test seam: told of every end the kernel decides for a live transition, by reason.
    package var transitionEndObserver: ((TransitionKind, TransitionTermination) -> Void)?
    /// What the kernel reads of the machine; the kit hands an engine one that answers from tables.
    package let platform: any PlatformPort

    package var repairAttentionRequired = true

    package var reconcileQuietTicks = 0
    // Nothing in this process sets its environment after start, and each read rebuilds the
    // whole dictionary.
    let benchForceDrift = ProcessInfo.processInfo.environment["BENCH_FORCE_DRIFT"] != nil
    package var lastExternalActivityAt: CFAbsoluteTime?
    package var sessionSuspended = false
    var observationAttached = false
    var lastObservedCatalogVersion: UInt64 = .max

    /// `ports` answer for the machine. `uptime` and `deadlines` are the clock and the timer of the
    /// transition deadlines; a suite moves the first by hand and records the second. `laneClock` is
    /// the clock and the wakes of the retries and the read-backs of the frame writes on their lanes.
    package init(ports: KernelPorts, config: Config, monitors: [MonitorInfo]? = nil,
         clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         deadlines: DeadlineScheduler = .mainLoop, laneClock: LaneClock = .lane) {
        let platform = ports.platform
        self.platform = platform
        self.ports = ports
        applier = FrameApplier(writer: ports.writer, clock: laneClock)
        self.clock = clock
        self.uptime = uptime
        self.deadlines = deadlines
        self.pictures = ports.pictures
        catalog = WindowCatalog(platform: platform, rules: config.windowRules)
        self.config = config
        publicationCoordinator = LayoutPublicationCoordinator(sequence: publicationSequence)
        store = WorkspaceStore(monitors: monitors ?? platform.monitors())
        regionAsks.attach(engine: self)
        changes.attach(engine: self)
        pictures.arrivals = self
        ports.watch.inbox = self
        applier.onWriteResults = { [weak self] succeeded, failed in
            guard let self else { return }
            defer { self.commit(at: .event) }
            let hasGaveUp = !self.gaveUpWrites.isEmpty
            let hasWarms = !self.snapshotWarms.isEmpty
            var warmed: [WindowId] = []
            for record in succeeded {
                if record.writeFailures == 0 && !hasGaveUp && !hasWarms { continue }
                let id = record.windowID
                guard self.catalog.fastRecords[id] === record else { continue }
                record.writeFailures = 0
                if hasGaveUp { self.gaveUpWrites.remove(id) }
                if hasWarms, self.snapshotWarms.remove(id) != nil { warmed.append(id) }
            }
            if !warmed.isEmpty, self.slidesAnimate, let transitions = self.transitionExtension {
                transitions.prewarmSnapshots(of: warmed)
            }
            if self.hasTrackedWriteFailures && !succeeded.isEmpty {
                if !self.catalog.records.values.contains(where: { $0.writeFailures > 0 }) {
                    self.hasTrackedWriteFailures = false
                    self.updateSuccessReportDemand()
                }
            }
            guard !failed.isEmpty else { return }
            let identified = failed.filter { self.catalog.fastRecords[$0.windowID] === $0 }
            for record in identified {
                self.gaveUpWrites.insert(record.windowID)
                if hasWarms { self.snapshotWarms.remove(record.windowID) }
            }
            guard !self.platform.sessionIsBlind else { return }
            repairAttentionRequired = true
            for record in identified {
                record.writeFailures += 1
                self.hasTrackedWriteFailures = true
                if record.writeFailures >= FrameApplier.FailurePolicy.consecutiveFailureLimit {
                    self.demoteUnlessMinimized(record)
                }
            }
            self.updateSuccessReportDemand()
        }
        applier.setNeedsSuccessReport(false)
        applier.onFrameMismatch = { [weak self] id, target, observed in
            self?.handleFrameMismatch(id, target: target, observed: observed)
        }
    }

    package static func shouldDeferReconcile(
        lastInputActivityAt: CFAbsoluteTime?,
        pendingFrameWrites: Bool
    ) -> Bool {
        if pendingFrameWrites { return true }
        guard let lastInputActivityAt else { return false }
        return CFAbsoluteTimeGetCurrent() - lastInputActivityAt < 0.5
    }

    public func start(promptForAccessibility: Bool = false) -> Bool {
        guard platform.accessibilityTrusted(prompt: promptForAccessibility) else {
            if promptForAccessibility {
                FileHandle.standardError.write(
                    Data(
                        "[wm] Accessibility permission missing; requested the system permission dialog.\n".utf8
                    )
                )
            }
            return false
        }

        attachObservation()
        startSpaceTracking()
        restoreOrRebuild()

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else { return }
            Trace.Metrics.flushIfDue()
            guard !self.slideInFlight else {
                if !self.sessionSuspended { self.observeSpaceTopology() }
                self.reconcileQuietTicks = 0
                timer.tolerance = 0.25
                return
            }
            guard !Engine.shouldDeferReconcile(
                lastInputActivityAt: self.lastInputActivityAt,
                pendingFrameWrites: self.applier.hasPendingWork
                    || self.displayWork.values.contains { $0.pan.pending }
                    || self.changes.hasActiveDrags
            ) else {
                if !self.sessionSuspended { self.observeSpaceTopology() }
                self.reconcileQuietTicks = 0
                timer.tolerance = 0.25
                return
            }
            self.reconcileScanTick()
            timer.tolerance = self.reconcileQuietTicks >= 4 ? 0.5 : 0.25
        }
        timer.tolerance = 0.25
        reconcileTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    /// Ends the monitor's operations (nil: every monitor) as cancelled, then asks the
    /// provider to cancel: the kernel releases its state first, so a settle the provider
    /// reports from inside cancel finds nothing live. With `settle` the kernel runs each
    /// operation's handling at once, so nothing waits for the provider; shutdown passes
    /// false because it restores every window anyway.
    package func stopTransitions(on monitor: MonitorId? = nil, except windows: Set<WindowId> = [], settle: Bool = true) {
        for operation in publicationCoordinator.live(on: monitor).map(\.operation) {
            if settle {
                transitionEnded(operation, .cancelled)
            } else {
                transitionRevoked(operation, .cancelled)
            }
        }
        transitionExtension?.cancel(on: monitor, except: windows)
        armTransitionDeadline()
    }

    /// What the daemon captured of the region's owner before the plugin stopped. An owner that
    /// resigned answers nothing, so the plan stands in for it: the layout composes the
    /// reservation it captured, and its windows take the frames it named.
    struct RegionRestoration {
        struct Display {
            let frame: Box
            var windows: [WindowId]
            /// The owner's windows of the display's archived contexts; they take the same frame.
            var archived: [WindowId]
        }

        /// The reservation the owner answered when the daemon captured the plan.
        let reservation: RegionReservation?
        /// Per display, what the owner's windows take.
        var displays: [MonitorId: Display]
    }

    /// From the last `captureRegionRestoration()`; nil while nobody asked, and then the owner
    /// is asked as the restore runs.
    var regionRestoration: RegionRestoration? {
        didSet { regionAsks.vacantReservation = regionRestoration?.reservation }
    }

    /// Asks the owner of the region what its windows take when the daemon stops. The daemon
    /// asks before it stops the plugins; `shutdownRestore()` restores from the answer.
    package func captureRegionRestoration() {
        regionRestoration = restoredRegion()
    }

    /// The windows the owner of the region archived with the Space contexts of `monitor`'s display
    /// (Dec 18): the contexts of another display keep the windows of that display.
    func archivedRegionWindows(on monitor: MonitorInfo) -> [WindowId] {
        spaceContexts
            .filter { $0.key.display == monitor.display }
            .values
            .flatMap { region.archivedWindows(in: $0.region) }
    }

    private func restoredRegion() -> RegionRestoration {
        var displays: [MonitorId: RegionRestoration.Display] = [:]
        for monitor in store.monitors {
            guard let restore = region.shutdownRestore(on: monitor) else { continue }
            let archived = archivedRegionWindows(on: monitor)
            displays[monitor.id] = RegionRestoration.Display(
                frame: restore.frame, windows: restore.windows, archived: archived)
        }
        return RegionRestoration(reservation: region.regionReservation, displays: displays)
    }

    public func shutdownRestore() {
        changes.cancelGesturesBeforeSaving()
        persistStateNow()
        reconcileTimer?.invalidate()
        spaceChangeConfirmTimer?.invalidate()
        spaceChangeConfirmTimer = nil
        pendingSpaceSnapshot = nil
        for work in displayWork.values { work.pan.cancel() }
        changes.shutdown()
        askOverlay { $0.close(immediate: true) }
        stopTransitions(settle: false)

        for monitor in store.monitors {
            restoreMonitor(monitor)
        }
    }

    public func tilingArea(for monitor: MonitorInfo) -> Box {
        var area = monitor.workArea.insetBy(max(config.outerGap, 0))
        if let reservation = region.regionReservation, reservation.reserves,
            reservation.monitor == monitor.id
        {
            let reserved = reservation.width + max(config.innerGap, 0)
            if area.width - reserved > 100 {
                area.width -= reserved
            }
        }
        return area
    }

    public func setOverlayRetreat(on: Bool, monitorID: MonitorId) {
        defer { commit(at: .command) }
        if on {
            landCover(on: monitorID)
            guard let workspace = store.activeWorkspace(for: monitorID),
                !workspace.overlayRetreat
            else { return }
            workspace.overlayRetreat = true
            if let monitor = store.monitor(with: monitorID) {
                relayout(monitor: monitor, animated: false)
            }
            return
        }
        for monitor in store.monitors {
            let armed = store.workspaces(for: monitor.id).filter { $0.overlayRetreat }
            if armed.isEmpty { continue }
            for workspace in armed {
                workspace.overlayRetreat = false
            }
            relayout(monitor: monitor, animated: false)
        }
    }

    func isOverlayRetreatActive(for id: WindowId, locations: WindowLocations? = nil) -> Bool {
        guard let location = assignment(of: id, in: locations),
            let workspace = store.workspace(monitorID: location.monitor, index: location.index)
        else { return false }
        return workspace.overlayRetreat
    }

    public func layoutGeometry(_ state: WorkspaceState, monitor: MonitorInfo) -> Geometry {
        layoutGeometry(state, monitor: monitor, area: tilingArea(for: monitor))
    }

    func layoutGeometry(_ state: WorkspaceState, monitor: MonitorInfo, area: Box) -> Geometry {
        #if DEBUG
        layoutWalks += 1
        #endif
        let count = state.columns.count
        guard count > 0 else { return Geometry() }
        let visible = visibleColumns(on: monitor.id)
        let pageColumns = min(count, visible)
        let gap = max(config.innerGap, 0)
        let gapFraction = area.width > 0 ? gap / area.width : 0
        let fraction = pageColumns <= 1
            ? 1.0
            : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
        let rowGapFraction = area.height > 0 ? gap / area.height : 0
        if state.pageGroups.isEmpty {
            if area.width <= 0 || area.height <= 0 || !catalog.hasSizeConstraints(in: state.columns) {
                var result = Geometry()
                var totalWindows = 0
                for column in state.columns { totalWindows += column.count }
                result.boxes.reserveCapacity(totalWindows)
                let colWidth = area.width * fraction
                let clampedRowGapFraction = max(0, rowGapFraction)
                var x = 0.0
                for columnIndex in 0..<count {
                    if columnIndex > 0 { x += gap }
                    let column = state.columns[columnIndex]
                    let rowCount = column.count
                    if rowCount > 0 {
                        let available = max(0, 1 - clampedRowGapFraction * Double(rowCount - 1))
                        let height = area.height * (available / Double(rowCount))
                        var y = 0.0
                        for slot in 0..<rowCount {
                            if slot > 0 { y += gap }
                            result.boxes[column[slot]] = Box(x: x, y: y, width: colWidth, height: height)
                            y += height
                        }
                    }
                    x += colWidth
                }
                result.contentWidth = x
                return result
            }
        }
        let policy = LayoutPolicy(visibleColumns: visible)
        let preferred = state.displayedPage.flatMap { Model.profileForPage(state, $0) }
        var widths = Model.applyGroupColumnWidths(
            state,
            policy: policy,
            widths: Array(repeating: fraction, count: count),
            gapFraction: gapFraction,
            preferredGroup: preferred,
            ordinaryOnly: preferred == nil
        )
        var heights = Model.groupRowHeights(state, policy: policy, gapFraction: rowGapFraction)
        if area.width > 0, area.height > 0 {
            var minimumWidths: [Int: Double] = [:]
            for (column, ids) in state.columns.enumerated() {
                var minimumHeights: [Int: Double] = [:]
                for (row, id) in ids.enumerated() {
                    guard let minimum = catalog.records[id]?.minimumSize else { continue }
                    minimumWidths[column] = max(minimumWidths[column] ?? 0, minimum.width / area.width)
                    minimumHeights[row] = minimum.height / area.height
                }
                if !minimumHeights.isEmpty {
                    Self.reserveFixedSizes(&heights[column], minimum: minimumHeights, extent: area.height)
                }
            }
            if !minimumWidths.isEmpty {
                let first = state.displayedPage.flatMap { page in
                    state.columns.firstIndex { $0.contains(page.anchorWindow) }
                } ?? 0
                let page = first..<min(count, first + pageColumns)
                Self.reserveFixedSizes(&widths, minimum: minimumWidths, extent: area.width, page: page)
            }
        }
        return Model.geometry(
            state,
            Box(x: 0, y: 0, width: area.width, height: area.height),
            columnWidths: widths,
            rowHeights: heights,
            columnGap: gap,
            rowGap: gap
        )
    }

    private static func reserveFixedSizes(
        _ shares: inout [Double], minimum: [Int: Double], extent: Double, page: Range<Int>? = nil
    ) {
        let indices = page ?? shares.indices
        var deficit = 0.0
        for (index, required) in minimum where required > shares[index] {
            if indices.contains(index) { deficit += required - shares[index] }
            shares[index] = required
        }
        guard deficit > 0 else { return }
        let slack = indices.map { max(0, shares[$0] - (minimum[$0] ?? 1 / extent)) }
        let available = slack.reduce(0, +)
        guard available > 0 else { return }
        let take = min(1, deficit / available)
        for (index, extra) in zip(indices, slack) { shares[index] -= extra * take }
    }

    package static func alignBoxPreservingSize(_ box: Box) -> Box {
        Box(
            x: box.x.rounded(),
            y: box.y.rounded(),
            width: max(1, box.width.rounded()),
            height: max(1, box.height.rounded())
        )
    }

    struct ResolvedTargets {
        let boxes: [WindowId: Box]
        let parked: Set<WindowId>
    }

    package func resolveTargetBoxes(
        monitor: MonitorInfo,
        workspaceIndex: Int,
        pinViewport: Bool = false
    ) -> [WindowId: Box] {
        resolveTargets(
            monitor: monitor,
            workspaceIndex: workspaceIndex,
            pinViewport: pinViewport
        ).boxes
    }

    func resolveTargets(
        monitor: MonitorInfo,
        workspaceIndex: Int,
        pinViewport: Bool = false
    ) -> ResolvedTargets {
        guard let workspace = store.workspace(monitorID: monitor.id, index: workspaceIndex) else {
            return ResolvedTargets(boxes: [:], parked: [])
        }
        Model.pruneGroups(&workspace.state, policy: modelPolicy(on: monitor.id))
        let area = tilingArea(for: monitor)
        var result: [WindowId: Box] = [:]
        var parked: Set<WindowId> = []
        let corner = ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        func park(_ id: WindowId, _ size: (width: Double, height: Double)) {
            result[id] = parker.parkedFrame(
                windowSize: size,
                monitor: monitor,
                corner: corner
            )
            parked.insert(id)
        }

        // Fast fused path: compute screen boxes directly without allocating an intermediate Geometry.boxes dictionary.
        let columns = workspace.state.columns
        var usedFastPath = false
        if workspace.state.pageGroups.isEmpty {
            if columns.isEmpty {
                #if DEBUG
                layoutWalks += 1
                #endif
                workspace.state.viewport = Model.clampViewport(workspace.state.viewport, 0, area.width)
                usedFastPath = true
            } else {
                if area.width <= 0 || area.height <= 0 || !catalog.hasSizeConstraints(in: columns) {
                    #if DEBUG
                    layoutWalks += 1
                    #endif
                    let count = columns.count
                    let visible = visibleColumns(on: monitor.id)
                    let pageColumns = min(count, visible)
                    let gap = max(config.innerGap, 0)
                    let gapFraction = area.width > 0 ? gap / area.width : 0
                    let fraction = pageColumns <= 1
                        ? 1.0
                        : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
                    let colWidth = area.width * fraction
                    let rowGapFraction = area.height > 0 ? max(0, gap / area.height) : 0
                    let contentWidth = Double(count) * colWidth + Double(count - 1) * gap
                    if !pinViewport, let page = workspace.state.displayedPage {
                        for c in 0..<count {
                            if columns[c].contains(page.anchorWindow) {
                                workspace.state.viewport = Double(c) * (colWidth + gap)
                                break
                            }
                        }
                    }
                    let viewport = Model.clampViewport(workspace.state.viewport, contentWidth, area.width)
                    workspace.state.viewport = viewport
                    var totalWindows = 0
                    for column in columns { totalWindows += column.count }
                    result.reserveCapacity(totalWindows)
                    if count > visible {
                        parked.reserveCapacity(totalWindows)
                    }
                    var x = 0.0
                    for columnIndex in 0..<count {
                        if columnIndex > 0 { x += gap }
                        let column = columns[columnIndex]
                        let rowCount = column.count
                        if rowCount > 0 {
                            let available = max(0, 1 - rowGapFraction * Double(rowCount - 1))
                            let height = area.height * (available / Double(rowCount))
                            var y = 0.0
                            for slot in 0..<rowCount {
                                if slot > 0 { y += gap }
                                let id = column[slot]
                                let screenBox = Engine.alignBoxPreservingSize(
                                    Box(x: x + area.x - viewport, y: y + area.y, width: colWidth, height: height)
                                )
                                if screenBox.overlaps(area) {
                                    result[id] = screenBox
                                } else {
                                    park(id, (screenBox.width, screenBox.height))
                                }
                                y += height
                            }
                        }
                        x += colWidth
                    }
                    usedFastPath = true
                }
            }
        }
        if !usedFastPath {
            let geometry = layoutGeometry(workspace.state, monitor: monitor, area: area)
            if !pinViewport, let page = workspace.state.displayedPage,
                let anchor = geometry.boxes[page.anchorWindow]
            {
                workspace.state.viewport = anchor.x
            }
            workspace.state.viewport = Model.clampViewport(
                workspace.state.viewport,
                geometry.contentWidth,
                area.width
            )
            result.reserveCapacity(geometry.boxes.count)
            for (id, box) in geometry.boxes {
                let screenBox = Engine.alignBoxPreservingSize(
                    Box(
                        x: box.x + area.x - workspace.state.viewport,
                        y: box.y + area.y,
                        width: box.width,
                        height: box.height
                    )
                )
                let frame = catalog.records[id]?.fittingTile(screenBox) ?? screenBox
                if frame.overlaps(area) {
                    result[id] = frame
                } else {
                    park(id, (frame.width, frame.height))
                }
            }
        }
        // A pinned window takes the provider's frame. On the grid it is one of the columns the
        // page lays out; off the grid it is one of the floats, and a solitary pin parks the rest
        // of them as it parks the other columns.
        let layoutMembers: [WindowId: Box] = workspace.grid.isOn ? result : workspace.floating
        if let pinned = pinnedFrame(monitor: monitor.id, workspaceIndex: workspaceIndex),
            layoutMembers[pinned.pin.window] != nil
        {
            result[pinned.pin.window] = catalog.records[pinned.pin.window]?.fittingTile(pinned.frame) ?? pinned.frame
            parked.remove(pinned.pin.window)
            if pinned.pin.solitary {
                for (id, box) in layoutMembers where id != pinned.pin.window {
                    park(id, (box.width, box.height))
                }
            }
        }
        if workspace.overlayRetreat,
            layoutPin(monitor: monitor.id, workspaceIndex: workspaceIndex)?.solitary != true
        {
            let bottom = monitor.workArea.y + monitor.workArea.height
            let retreating = result
            for (id, box) in retreating {
                result[id] = Box(
                    x: box.x,
                    y: bottom - 1,
                    width: box.width,
                    height: box.height
                )
            }
        }
        return ResolvedTargets(boxes: result, parked: parked)
    }

    func singleWindowTarget(
        _ id: WindowId,
        monitor: MonitorInfo,
        workspaceIndex: Int
    ) -> Box? {
        guard let context = workspaceContext(monitorID: monitor.id, index: workspaceIndex) else {
            return nil
        }
        let viewport = context.workspace.state.viewport
        defer { context.workspace.state.viewport = viewport }
        return resolveTargetBoxes(monitor: monitor, workspaceIndex: workspaceIndex)[id]
    }

    package struct DropPlanContext {
        package let targets: [WindowId: Box]
        package let dropArea: Box
        package let viewport: Double

        package func contentPoint(_ screen: Point) -> Point {
            Point(x: screen.x + viewport, y: screen.y)
        }
    }

    package func dropPlanContext(
        monitor: MonitorInfo,
        workspaceIndex: Int,
        pinViewport: Bool = false
    ) -> DropPlanContext {
        dropPlanContext(monitor: monitor, workspaceIndex: workspaceIndex, pinViewport: pinViewport, resolved: nil)
    }

    func dropPlanContext(
        monitor: MonitorInfo,
        workspaceIndex: Int,
        pinViewport: Bool,
        resolved preview: ResolvedTargets?
    ) -> DropPlanContext {
        let resolved = preview ?? resolveTargets(
            monitor: monitor,
            workspaceIndex: workspaceIndex,
            pinViewport: pinViewport
        )
        let viewport = store.workspace(monitorID: monitor.id, index: workspaceIndex)?.state.viewport ?? 0
        return DropPlanContext(
            targets: resolved.boxes
                .filter { !resolved.parked.contains($0.key) }
                .mapValues { box in
                    Box(x: box.x + viewport, y: box.y, width: box.width, height: box.height)
                },
            dropArea: Box(
                x: monitor.workArea.x + viewport,
                y: monitor.workArea.y,
                width: monitor.workArea.width,
                height: monitor.workArea.height
            ),
            viewport: viewport
        )
    }

    /// Parks every inactive workspace of `monitor` so its windows take the sizes the current
    /// layout gives them now (both visible pages and off-screen horizontally scrolled columns),
    /// rather than resizing on the switch or pan that shows them.
    package func parkInactiveWorkspaces(on monitor: MonitorInfo) {
        guard !suspendedDisplays.contains(monitor.id) else { return }
        let shown = store.activeWorkspaceIndex(for: monitor.id)
        for index in store.workspaces(for: monitor.id).indices where index != shown {
            park(monitorID: monitor.id, workspaceIndex: index)
        }
    }

    package func relayoutAll(animated: Bool) {
        applier.withCoalescedBatches {
            for monitor in store.monitors {
                relayoutInternal(monitor: monitor, animated: animated, refreshCapture: false)
                parkInactiveWorkspaces(on: monitor)
            }
        }
        refreshCaptureWanted()
    }

    package func relayout(monitor: MonitorInfo, animated: Bool, snap: Set<WindowId> = [], opening: Set<WindowId> = []) {
        relayoutInternal(monitor: monitor, animated: animated, snap: snap, opening: opening, refreshCapture: true)
    }

    func relayoutInternal(
        monitor: MonitorInfo,
        animated: Bool,
        snap: Set<WindowId> = [],
        opening: Set<WindowId> = [],
        refreshCapture: Bool
    ) {
        let index = store.activeWorkspaceIndex(for: monitor.id)
        healModel(monitorID: monitor.id, workspaceIndex: index)
        selectFocusedPage(monitor: monitor, workspaceIndex: index)
        publishLayout(monitor: monitor, animated: animated, snap: snap, opening: opening)
        region.layoutPublished(on: monitor)
        raiseReservedRegionAboveSolitaryPin()
        if refreshCapture, overlay?.isOpen == true {
            refreshCaptureWanted()
        }
    }

    package func forgetWindowRecord(_ id: WindowId) {
        focusArbiter.forgetWindow(id)
        let pid = catalog.fastRecords[id]?.pid
        forgetWindowFromArchivedContexts(id)
        catalog.forget(id)
        gaveUpWrites.remove(id)
        snapshotWarms.remove(id)
        ports.watch.forget(window: id)
        appliedBoxes.removeValue(forKey: id)
        if let pid, !catalog.records.values.contains(where: { $0.pid == pid }) {
            nativeFullscreenBlindPids.remove(pid)
        }
    }

    /// Runs what the owner of the region asked for from inside an answer, once the outermost
    /// answer ended: one relayout, one notice, one save, one commit.
    func runQueuedRegionEffects() {
        guard askingRegion == 0, !queuedRegionEffects.order.isEmpty else { return }
        let effects = queuedRegionEffects
        queuedRegionEffects = QueuedRegionEffects()
        effects.run(on: self)
    }

    /// Whether `id` belongs to the region's owner or to a plugin's floating claim: the windows
    /// the kernel's placement, recovery and adoption leave alone.
    package func isOwned(_ id: WindowId) -> Bool {
        region.regionWindow(id) || catalog.floatingOwners[id] != nil
    }

    package func forgetWindow(_ id: WindowId) {
        region.windowForgotten(id)
        endRegionHold(id)
        deferred.adoptions.removeAll { $0 == id }
        pendingMissedAdoptions.remove(id)
        titleReads.removeValue(forKey: id)
        nativeFullscreenProbes.remove(id)
        forgetWindowRecord(id)
        applier.forget(window: id)
        changes.windowRemoved(id)
        removeWindow(id: id)
    }

    package func removeWindow(id: WindowId, preservingPinsIn destination: Workspace? = nil) {
        if let location = tiledAssignment(of: id),
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        {
            let workspace = context.workspace
            Model.remove(&workspace.state, id, policy: modelPolicy(on: location.monitor))
            if workspace.state.focused == id {
                workspace.state.focused = workspace.state.columns.first?.first ?? workspace.floating.keys.min()
            }
            if workspace !== destination { releaseStaleLayoutPins(in: context) }
        }
        if let location = floatingAssignment(of: id), location.index >= 0,
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        {
            let workspace = context.workspace
            workspace.floating[id] = nil
            if case .off(var kept) = workspace.grid {
                Model.remove(&kept, id, policy: modelPolicy(on: location.monitor))
                // Model.remove does not touch the focus: the kept layout would hold a window
                // that is gone, and the grid would come back with no focus at all.
                if kept.focused == id {
                    kept.focused = kept.columns.first?.first
                }
                workspace.grid = .off(kept: kept)
            }
            if workspace.state.focused == id {
                workspace.state.focused = workspace.state.columns.first?.first ?? workspace.floating.keys.min()
            }
            if workspace !== destination { releaseStaleLayoutPins(in: context) }
        }
        deferred.tilingModeRestores[id] = nil
        deferred.floatingRestores[id] = nil
        deferred.createdPlacements[id] = nil
        pinnedPlacements[id] = nil
    }

    package func screensChanged() {
        defer { commit(at: .event) }
        let monitors = platform.monitors()
        guard !monitors.isEmpty else { return }
        let affected = updateDisplayContexts(to: monitors)
        validateTopologyBeforeMutation()
        transitionExtension?.displaysChanged(
            keeping: Set(store.monitors.map(\.id)),
            prewarm: store.monitors.filter { affected.contains($0.id) }
        )
        for monitor in store.monitors where affected.contains(monitor.id) && !suspendedDisplays.contains(monitor.id) {
            parkInactiveWorkspaces(on: monitor)
            relayout(monitor: monitor, animated: false)
        }
        askOverlay { $0.refresh() }
        refreshCaptureWanted()
        fullReconcileAsync()
        persistState()
    }

    /// Asks the outlet. An ask nested in an ask is dropped: an outlet that calls the kernel
    /// back from inside an ask would ask itself without end.
    func askOverlay(_ ask: (any OverviewPresenting) -> Void) {
        guard let overlay else { return }
        guard !askingOverlay else {
            Trace.log("overview ask dropped: an outlet re-entered the kernel")
            return
        }
        askingOverlay = true
        defer { askingOverlay = false }
        ask(overlay)
    }

    /// What a reload of the configuration does, in order: every plugin reads the new file
    /// first, so that the kernel's own reload, which asks the region's owner what it holds
    /// (`RegionExtension.settingsChanged()`), meets settings the owner has already read. Answers
    /// each plugin's cursor, in the order of `plugins`.
    public func reload(
        _ load: ConfigLoad, plugins: [(name: String, plugin: any WmPlugin, host: any PluginHost)]
    ) -> [PluginSettings] {
        let settings = plugins.map { seat in
            let cursor = load.settings(for: seat.name)
            seat.plugin.reload(
                context: PluginContext(
                    config: load.config, host: seat.host, settings: cursor,
                    stateDirectory: PluginContext.stateDirectory(for: seat.name)))
            return cursor
        }
        reloadConfig(load.config)
        return settings
    }

    public func reloadConfig(_ newConfig: Config) {
        defer { commit(at: .command) }
        let columnsChanged = newConfig.visibleColumns != config.visibleColumns
        config = newConfig
        catalog.rules = newConfig.windowRules
        region.settingsChanged()
        regionChanged.send()
        askOverlay { $0.close(immediate: false) }
        stopTransitions()
        noteDecoration(.appearanceChanged(config))
        closePictures()
        for monitor in store.monitors {
            let active = store.activeWorkspaceIndex(for: monitor.id)
            for (index, workspace) in store.workspaces(for: monitor.id).enumerated() {
                pruneGroupsKeepingThePage(
                    workspace,
                    monitor: monitor,
                    index: index,
                    policy: modelPolicy(on: monitor.id)
                )
                if columnsChanged, visibleColumnsByDisplay[monitor.display] == nil,
                    index == active, workspace.state.focused != nil {
                    workspace.state.focused = nil
                }
            }
        }
        relayoutAll(animated: false)
    }

    package func workspaceContext(
        monitorID: MonitorId,
        index: Int
    ) -> (monitor: MonitorInfo, workspace: Workspace)? {
        guard let monitor = store.monitor(with: monitorID),
            store.workspaces(for: monitorID).indices.contains(index)
        else { return nil }
        return (monitor, store.workspaces(for: monitorID)[index])
    }

    package enum DragGate {
        package static let minimumAge: CFAbsoluteTime = 0.65
    }

    package func currentFrontmostPid() -> pid_t? {
        platform.frontmostPID
    }

    /// Where the pointer was last seen, by a mouse event on the tap or by a
    /// read; the decoration tick takes it from here rather than asking the
    /// window server sixty times a second.
    private(set) var pointerLocationSeen: Point?

    /// A pointer event the input controller saw: where it put the pointer, and whether a drag
    /// carried it there, which the change interpreter is told as it was when told apart.
    package func notePointerEvent(_ point: Point, dragged: Bool = false) {
        pointerLocationSeen = point
        noteDecoration(.changed)
        if dragged { changes.pointerDragged() }
    }

    package func pointerLocation() -> Point? {
        guard let point = platform.pointerLocation else { return nil }
        pointerLocationSeen = point
        return point
    }

    /// The pointer the decoration reads: where an event last put it, else where the machine has it.
    func decorationPointer() -> Point? {
        pointerLocationSeen ?? pointerLocation()
    }

    func isParkedTarget(_ id: WindowId, actual: Box) -> Bool {
        guard let target = lastApplied[id] else { return false }
        return parker.matchesParkedTarget(actual, target: target, monitors: store.monitors)
    }
}
