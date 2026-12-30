import AppKit
import CoreGraphics
import Foundation
import WmCore
import QuartzCore
@preconcurrency import ScreenCaptureKit

final class WorkspaceSlide {
    typealias Entry = TransitionEntry
    static let captureDeadline: CFTimeInterval = 0.15

    private var panels: [MonitorId: NSPanel] = [:]
    private var presentedPanel: NSPanel?
    private var animatedLayers: [(layer: CALayer, target: Box)] = []
    private var presentedViewport: Box?
    private var completionWork: DispatchWorkItem?

    private var activeToken: UUID?
    private var activeRealFrames: (() -> Void)?
    private var activeCompletion: (() -> Void)?

    private(set) var isActive = false

    private let desktopImage: (MonitorInfo) -> CGImage?

    init(desktopImage: @escaping (MonitorInfo) -> CGImage?) {
        self.desktopImage = desktopImage
    }

    /// Whether the slide's pictures are on screen on `monitor`: the cover is taken from the
    /// moment `animate` takes it, and shows nothing until its captures are in.
    func isPresenting(on monitor: MonitorId) -> Bool {
        isActive && presentedPanel === panels[monitor]
    }

    /// The cover is taken under an overlay too, as the overview stands over the display while it
    /// asks for a switch: the display's capture leaves this process's windows out, the overlay
    /// among them, so the leaving windows are cropped from it as on any switch. `overlayOpen` says
    /// one stands: it may be younger than the held list of windows, which is read anew then.
    @discardableResult
    func animate(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [Entry],
        duration: Double,
        overlayOpen: Bool = false,
        applyRealFrames: @escaping () -> Void,
        completion: @escaping () -> Void
    ) -> Bool {
        guard !isActive, duration > 0, !entries.isEmpty else { return false }
        isActive = true
        let token = UUID()
        activeToken = token
        activeRealFrames = applyRealFrames
        activeCompletion = completion

        Task(priority: .userInitiated) { [weak self] in
            do {
                let captured = try await Self.withDeadline(Self.captureDeadline) {
                    try await Self.captureSnapshots(
                        entries, viewport: viewport, monitor: monitor, rereadList: overlayOpen)
                }
                await MainActor.run { [weak self] in
                    self?.beginPresentation(
                        monitor: monitor,
                        viewport: viewport,
                        snapshots: captured.snapshots,
                        wallpaper: self?.desktopImage(monitor) ?? captured.display,
                        duration: duration,
                        token: token
                    )
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeToken == token else { return }
                    self.finishActive()
                }
            }
        }
        return true
    }

    private enum ProxyError: Error {
        case windowUnavailable(WindowId)
        case captureDeadline
    }

    private static let shareableTTL: CFTimeInterval = 1.0
    private static var shareableCache: (at: CFAbsoluteTime, windows: [WindowId: SCWindow], displays: [SCDisplay])?
    private static var shareableCleanupWork: DispatchWorkItem?
    private static let shareableLock = NSLock()

    /// The windows and the displays of one ask, held for `shareableTTL`.
    private static func shareableContent() async throws -> (windows: [WindowId: SCWindow], displays: [SCDisplay]) {
        if let cached = shareableLock.withLock(Self.freshShareableCache) {
            return (cached.windows, cached.displays)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        let windows = Dictionary(
            content.windows.map { (WindowId($0.windowID), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let capturedAt = CFAbsoluteTimeGetCurrent()
        shareableLock.withLock {
            shareableCache = (capturedAt, windows, content.displays)
            shareableCleanupWork?.cancel()
            let work = DispatchWorkItem {
                shareableLock.withLock {
                    if let current = shareableCache, CFAbsoluteTimeGetCurrent() - current.at >= shareableTTL {
                        shareableCache = nil
                    }
                    shareableCleanupWork = nil
                }
            }
            shareableCleanupWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + shareableTTL + 0.25, execute: work)
        }
        return (windows, content.displays)
    }

    private static func freshShareableCache() -> (at: CFAbsoluteTime, windows: [WindowId: SCWindow], displays: [SCDisplay])? {
        shareableCache.flatMap { CFAbsoluteTimeGetCurrent() - $0.at < shareableTTL ? $0 : nil }
    }


    /// Races the operation against the deadline. A task group would wait for
    /// the cancelled operation before the deadline's error got out, and the
    /// captures do not stop, so the deadline bounded nothing. The operation
    /// runs unstructured; past the deadline it is cancelled and its result
    /// dropped.
    private static func withDeadline<T: Sendable>(
        _ seconds: CFTimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let race = DeadlineRace<T>()
        return try await race.run(operation, seconds: seconds, timeout: ProxyError.captureDeadline)
    }

    /// The display as it is, without this process's windows: the overview's overlay, the active
    /// border, the side panel button and the wallpaper panel stand over it, and a crop of a
    /// window under one of them would hold it. Measured on Dec 18, a panel of this process
    /// covering the display is 99 percent of the capture unasked and none with it excluded.
    /// `rereadList` drops the held list of windows first: a window created since it was read is
    /// in no list but the window server's. Measured on Dec 18, a fresh list costs 29 to 36 ms,
    /// under the overlay that hides the wait.
    static func captureDisplay(_ monitor: MonitorInfo) async throws -> CGImage {
        // One ask for the display and for this process's windows: two asks a second's cache
        // apart could read the content twice. (Dec 18)
        let content = try await shareableContent()
        guard let display = content.displays.first(where: { $0.displayID == monitor.id }) else {
            throw ProxyError.windowUnavailable(WindowId(0))
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = content.windows.values.filter { $0.owningApplication?.processID == pid }
        let filter = SCContentFilter(display: display, excludingWindows: own)
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false
        let image: CGImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        return image
    }

    static func captureFromDisplay(
        _ entries: [Entry],
        monitor: MonitorInfo,
        image: CGImage
    ) -> [(Entry, CGImage)] {
        guard monitor.frame.width > 0 else { return [] }
        let scale = Double(image.width) / monitor.frame.width
        var cropped: [(Entry, CGImage)] = []
        for entry in entries {
            let rect = CGRect(
                x: (entry.from.x - monitor.frame.x) * scale,
                y: (entry.from.y - monitor.frame.y) * scale,
                width: entry.from.width * scale,
                height: entry.from.height * scale
            ).integral
            // The rounding may ask for a pixel past the display's edge: that pixel is clipped. A
            // window that hangs off the display by more than that is left for its own capture.
            // (Dec 18)
            let clipped = rect.intersection(
                CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard rect.width > 1, rect.height > 1,
                rect.minX >= 0, rect.minY >= 0,
                !clipped.isNull, rect.maxX - clipped.maxX <= 1, rect.maxY - clipped.maxY <= 1,
                let subimage = image.cropping(to: clipped)
            else { continue }
            // Detach the cropped sub-image into its own bitmap so caching it never retains the
            // full-display CGDataProvider (~16-24 MB per display capture).
            cropped.append((entry, detachCroppedImage(subimage)))
        }
        return cropped
    }

    private static let snapshotColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let snapshotBitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private static func detachCroppedImage(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: snapshotColorSpace,
                bitmapInfo: snapshotBitmapInfo
            )
        else { return image }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Where an entry's snapshot is read first. The display's capture holds whatever is on
    /// screen at an entry's starting frame, this process's overlays aside, so an entry that
    /// starts on screen is cropped from it: that is the window as it is now.
    static func readsDisplayFirst(entry: Entry, viewport: Box?) -> Bool {
        guard let viewport else { return false }
        return !cacheEligible(entry: entry, viewport: viewport)
    }

    /// The cover stacks its pictures in the order the snapshots come back in, so that order is
    /// the entries', where a float follows the tiles it covers on screen. The captures land in
    /// their own order: the cache first, the display's crops next, each window's capture as it
    /// completes.
    static func snapshotsInEntryOrder(images: [WindowId: CGImage], entries: [Entry]) -> [(Entry, CGImage)] {
        entries.compactMap { entry in images[entry.id].map { (entry, $0) } }
    }

    /// The snapshots in the entries' order, and the display's capture when one was taken: it
    /// is the cover's wallpaper where the desktop has none.
    static func captureSnapshots(
        _ entries: [Entry],
        viewport: Box? = nil,
        monitor: MonitorInfo? = nil,
        rereadList: Bool = false
    ) async throws -> (snapshots: [(Entry, CGImage)], display: CGImage?) {
        // A window created since the list was read is in no list but the window server's.
        if rereadList { shareableLock.withLock { shareableCache = nil } }
        var available = try await shareableContent().windows
        if entries.contains(where: { available[$0.id] == nil }) {
            // A window the held list has not seen yet, or one it still holds after a close: the
            // list is read again, once, before a window is called unavailable.
            shareableLock.withLock { shareableCache = nil }
            available = try await shareableContent().windows
        }
        var windows: [SCWindow] = []
        for entry in entries {
            guard let window = available[entry.id] else {
                throw ProxyError.windowUnavailable(entry.id)
            }
            windows.append(window)
        }
        var images: [WindowId: CGImage] = [:]
        images.reserveCapacity(entries.count)
        var shown: [(Entry, SCWindow)] = []
        var parked: [(Entry, SCWindow)] = []
        for (entry, window) in zip(entries, windows) {
            if Self.readsDisplayFirst(entry: entry, viewport: viewport) {
                shown.append((entry, window))
            } else if let image = Self.cachedSnapshot(for: entry.id, current: window.frame.size) {
                images[entry.id] = image
            } else {
                parked.append((entry, window))
            }
        }
        let ordered = { snapshotsInEntryOrder(images: images, entries: entries) }
        guard !shown.isEmpty || !parked.isEmpty else { return (ordered(), nil) }
        let shownWindows = shown
        let parkedWindows = parked
        // The shown windows are cropped from the display's capture; a parked window that missed
        // the cache is captured on its own while the display is captured, not after it, so the
        // two wait on each other's start and the deadline sees the longer alone. (Dec 18)
        async let own = Self.captureWindows(parkedWindows)
        async let crops = Self.captureCrops(shownWindows.map(\.0), monitor: monitor)
        let (ownCaptured, cropped) = try await (own, crops)
        for (entry, image) in cropped.images {
            Self.storeSnapshot(id: entry.id, size: Self.croppedSize(entry), image: image)
            images[entry.id] = image
        }
        for (entry, image, size) in ownCaptured {
            Self.storeSnapshot(id: entry.id, size: size, image: image)
            images[entry.id] = image
        }
        let uncropped = shown.filter { images[$0.0.id] == nil }
        if !uncropped.isEmpty {
            for (entry, image, size) in try await Self.captureWindows(uncropped) {
                Self.storeSnapshot(id: entry.id, size: size, image: image)
                images[entry.id] = image
            }
        }
        return (ordered(), cropped.display)
    }

    /// Each window captured on its own, as they complete.
    private static func captureWindows(
        _ entries: [(Entry, SCWindow)]
    ) async throws -> [(Entry, CGImage, CGSize)] {
        try await withThrowingTaskGroup(of: (Entry, CGImage, CGSize).self) { group in
            for (entry, window) in entries {
                group.addTask {
                    let (image, size) = try await Self.captureWindow(window)
                    return (entry, image, size)
                }
            }
            var captured: [(Entry, CGImage, CGSize)] = []
            captured.reserveCapacity(entries.count)
            for try await triple in group { captured.append(triple) }
            return captured
        }
    }

    /// The shown windows cropped from the display's capture, and the capture itself.
    private static func captureCrops(
        _ entries: [Entry], monitor: MonitorInfo?
    ) async -> (images: [(Entry, CGImage)], display: CGImage?) {
        guard let monitor, !entries.isEmpty, let display = try? await captureDisplay(monitor) else {
            return ([], nil)
        }
        return (captureFromDisplay(entries, monitor: monitor, image: display), display)
    }

    /// The window as it is, with the size the picture shows. The list's frame of the window may
    /// be a second old, and a picture kept under it would miss the size it was taken at.
    private static func captureWindow(_ window: SCWindow) async throws -> (CGImage, CGSize) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = max(CGFloat(filter.pointPixelScale), 1)
        let configuration = SCStreamConfiguration()
        configuration.width = max(Int((filter.contentRect.width * scale).rounded()), 1)
        configuration.height = max(Int((filter.contentRect.height * scale).rounded()), 1)
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        return (image, Self.capturedSize(pixelsWide: image.width, pixelsHigh: image.height, scale: scale))
    }

    /// The size a snapshot is kept at, the key it is found by: a crop is the entry's starting
    /// frame, the rect it cut from the display, and a capture is the picture's own size.
    static func croppedSize(_ entry: Entry) -> CGSize {
        CGSize(width: entry.from.width, height: entry.from.height)
    }

    static func capturedSize(pixelsWide: Int, pixelsHigh: Int, scale: CGFloat) -> CGSize {
        let scale = max(scale, 1)
        return CGSize(width: CGFloat(pixelsWide) / scale, height: CGFloat(pixelsHigh) / scale)
    }

    static func cacheEligible(entry: Entry, viewport: Box) -> Bool {
        !entry.from.overlaps(viewport)
    }

    static var snapshotByteCap = 16 << 20
    private static var snapshotCache: [WindowId: (size: CGSize, image: CGImage, bytes: Int)] = [:]
    private static var snapshotOrder: [WindowId] = []
    private static var snapshotBytes = 0
    private static let snapshotLock = NSLock()

    static func clearSnapshots() {
        prewarmLock.lock()
        pendingPrewarmWork?.cancel()
        pendingPrewarmWork = nil
        pendingPrewarmIDs.removeAll()
        prewarmLock.unlock()
        snapshotLock.lock()
        snapshotCache.removeAll()
        snapshotOrder.removeAll()
        snapshotBytes = 0
        snapshotLock.unlock()
    }

    static func cachedSnapshot(for id: WindowId, current: CGSize) -> CGImage? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        guard let entry = snapshotCache[id] else { return nil }
        guard abs(entry.size.width - current.width) < 2,
            abs(entry.size.height - current.height) < 2 else { return nil }
        if let index = snapshotOrder.firstIndex(of: id) {
            snapshotOrder.remove(at: index)
            snapshotOrder.append(id)
        }
        return entry.image
    }

    static func storeSnapshot(id: WindowId, size: CGSize?, image: CGImage) {
        let bytes = image.bytesPerRow * image.height
        let stored = size ?? CGSize(width: image.width, height: image.height)
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        if let existing = snapshotCache[id] {
            snapshotBytes -= existing.bytes
            // Stored again is stored now: the order of eviction is the order of use. (Dec 18)
            if let index = snapshotOrder.firstIndex(of: id) {
                snapshotOrder.remove(at: index)
                snapshotOrder.append(id)
            }
        } else {
            snapshotOrder.append(id)
        }
        snapshotCache[id] = (stored, image, bytes)
        snapshotBytes += bytes
        while snapshotBytes > snapshotByteCap, let oldest = snapshotOrder.first {
            snapshotOrder.removeFirst()
            if let entry = snapshotCache.removeValue(forKey: oldest) {
                snapshotBytes -= entry.bytes
            }
        }
    }

    private static var pendingPrewarmIDs: Set<WindowId> = []
    private static var pendingPrewarmWork: DispatchWorkItem?
    private static let prewarmLock = NSLock()
    private static let prewarmCoalesceDelay: CFTimeInterval = 0.05

    /// The warm follows a resize that just landed, and the held list of windows may be a second
    /// old: it would ask for the size before the resize, and find the snapshot of that size. The
    /// list is dropped first, so the warm reads the frames the resize wrote. Calls arriving in a
    /// burst coalesce into one window-list read and capture pass.
    static func prewarmSnapshots(of windows: [WindowId]) {
        guard !windows.isEmpty else { return }
        prewarmLock.lock()
        pendingPrewarmIDs.formUnion(windows)
        pendingPrewarmWork?.cancel()
        let work = DispatchWorkItem {
            prewarmLock.lock()
            let batch = Array(pendingPrewarmIDs)
            pendingPrewarmIDs.removeAll()
            pendingPrewarmWork = nil
            prewarmLock.unlock()
            guard !batch.isEmpty else { return }
            let blank = Box(x: 0, y: 0, width: 0, height: 0)
            Task(priority: .utility) {
                _ = try? await withDeadline(0.5) {
                    try await captureSnapshots(
                        batch.map { Entry(id: $0, from: blank, to: blank) }, rereadList: true)
                }
            }
        }
        pendingPrewarmWork = work
        prewarmLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + prewarmCoalesceDelay, execute: work)
    }

    func finishNow() {
        guard isActive else { return }
        completionWork?.cancel()
        completionWork = nil
        if let panel = presentedPanel {
            if let viewport = presentedViewport {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for (layer, target) in animatedLayers {
                    layer.frame = localRect(target, viewport: viewport)
                }
                CATransaction.commit()
            }
            panel.orderOut(nil)
        }
        finishActive()
    }

    func cancel() {
        completionWork?.cancel()
        completionWork = nil
        dropPresentedPanel()
        animatedLayers.removeAll()
        presentedViewport = nil
        isActive = false
        activeToken = nil
        activeRealFrames = nil
        activeCompletion = nil
    }

    /// Hides and destroys the panel that showed the slide so an idle daemon retains no
    /// full-display backing store between workspace transitions.
    private func dropPresentedPanel() {
        guard let panel = presentedPanel else { return }
        panel.orderOut(nil)
        panel.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        panel.contentView = nil
        panel.close()
        for (id, existing) in panels where existing === panel {
            panels[id] = nil
        }
        presentedPanel = nil
        CATransaction.flush()
    }

    private func finishActive() {
        dropPresentedPanel()
        isActive = false
        activeToken = nil
        animatedLayers.removeAll()
        presentedViewport = nil
        activeRealFrames?()
        activeRealFrames = nil
        let completion = activeCompletion
        activeCompletion = nil
        completion?()
    }

    private func beginPresentation(
        monitor: MonitorInfo,
        viewport: Box,
        snapshots: [(Entry, CGImage)],
        wallpaper: CGImage?,
        duration: Double,
        token: UUID
    ) {
        guard isActive, activeToken == token else { return }
        let panel = panel(for: monitor, cover: viewport)
        guard let root = panel.contentView?.layer else {
            finishActive()
            return
        }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        if let wallpaper {
            let layer = CALayer()
            layer.contents = wallpaper
            layer.contentsGravity = .resizeAspectFill
            layer.frame = localRect(monitor.frame, viewport: viewport)
            root.addSublayer(layer)
        }

        animatedLayers.removeAll()
        for (entry, image) in snapshots {
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
            layer.frame = localRect(entry.from, viewport: viewport)
            root.addSublayer(layer)
            animatedLayers.append((layer: layer, target: entry.to))
        }

        presentedPanel = panel
        presentedViewport = viewport
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.contentView?.displayIfNeeded()
        CATransaction.flush()

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive, self.activeToken == token,
                self.presentedPanel === panel
            else { return }
            let real = self.activeRealFrames
            self.activeRealFrames = nil
            real?()

            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(Self.slideTimingFunction)
            for (layer, target) in self.animatedLayers {
                layer.frame = self.localRect(target, viewport: viewport)
            }
            CATransaction.commit()

            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isActive, self.activeToken == token else { return }
                self.presentedPanel?.orderOut(nil)
                self.finishActive()
            }
            self.completionWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    private static let slideTimingFunction = CAMediaTimingFunction(controlPoints: 0, 0.75, 0.15, 1)

    private func panel(for monitor: MonitorInfo, cover: Box) -> NSPanel {
        let frame = panelFrame(cover: cover)
        if let existing = panels[monitor.id] {
            if existing.frame != frame { existing.setFrame(frame, display: false) }
            return existing
        }
        let panel = makePanel(frame: frame)
        panels[monitor.id] = panel
        return panel
    }

    func prewarm(monitors: [MonitorInfo]) {
        // Warm only the wallpaper decode for animated slides; slide panels are created on demand
        // and destroyed when the slide lands so idle displays hold no full-screen IOSurface.
        for monitor in monitors {
            _ = desktopImage(monitor)
        }
    }

    func prune(keeping alive: Set<MonitorId>) {
        for (id, panel) in panels where !alive.contains(id) {
            if presentedPanel === panel { presentedPanel = nil }
            panel.orderOut(nil)
            panel.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            panel.contentView = nil
            panel.close()
            panels[id] = nil
        }
    }

    private func panelFrame(cover: Box) -> NSRect {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(
            x: cover.x,
            y: primaryMaxY - (cover.y + cover.height),
            width: cover.width,
            height: cover.height
        )
    }

    private func makePanel(frame: NSRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.colorSpace = .sRGB
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.masksToBounds = true
        panel.contentView = view
        return panel
    }

    private func localRect(_ box: Box, viewport: Box) -> CGRect {
        CGRect(
            x: box.x - viewport.x,
            y: viewport.height - (box.y - viewport.y + box.height),
            width: box.width,
            height: box.height
        )
    }
}

final class DeadlineRace<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var operation: Task<Void, Never>?
    private var timeoutWork: DispatchWorkItem?

    func run(
        _ work: @escaping @Sendable () async throws -> Value,
        seconds: CFTimeInterval,
        timeout: Error
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let workItem = DispatchWorkItem { [self] in
                finish(.failure(timeout))
            }
            lock.lock()
            self.continuation = continuation
            self.timeoutWork = workItem
            // Stored under the same lock finish() reads it under: the task may reach finish()
            // on another thread before this closure returns.
            operation = Task(priority: .userInitiated) { [self] in
                do {
                    finish(.success(try await work()))
                } catch {
                    finish(.failure(error))
                }
            }
            lock.unlock()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + seconds, execute: workItem
            )
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let operation = self.operation
        self.operation = nil
        let timeoutWork = self.timeoutWork
        self.timeoutWork = nil
        lock.unlock()
        timeoutWork?.cancel()
        guard let continuation else { return }
        if case .failure = result { operation?.cancel() }
        continuation.resume(with: result)
    }
}
