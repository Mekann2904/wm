import AppKit
import CoreGraphics
import Foundation
import QuartzCore
@preconcurrency import ScreenCaptureKit

final class WorkspaceSlide {
    struct Entry {
        let id: WindowId
        let from: Box
        let to: Box
    }

    private var panels: [MonitorId: NSPanel] = [:]
    private var presentedPanel: NSPanel?
    private var animatedLayers: [(layer: CALayer, target: Box)] = []
    private var presentedViewport: Box?
    private var completionWork: DispatchWorkItem?

    private var activeToken: UUID?
    private var activeRealFrames: (() -> Void)?
    private var activeCompletion: (() -> Void)?

    private(set) var isActive = false

    private let wallpaperCache: WallpaperCache

    init(wallpaperCache: WallpaperCache) {
        self.wallpaperCache = wallpaperCache
    }

    @discardableResult
    func animate(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [Entry],
        duration: Double,
        applyRealFrames: @escaping () -> Void,
        completion: @escaping () -> Void
    ) -> Bool {
        guard !isActive, duration > 0, !entries.isEmpty else { return false }
        isActive = true
        let token = UUID()
        activeToken = token
        activeRealFrames = applyRealFrames
        activeCompletion = completion

        let wallpaperRequest = wallpaperRequest(for: monitor)

        Task(priority: .userInitiated) { [weak self] in
            do {
                let snapshots = try await Self.withDeadline(
                    InteractionLatencyPolicy.proxyCaptureDeadlineSeconds
                ) {
                    try await Self.captureSnapshots(entries, viewport: viewport)
                }
                let wallpaper = wallpaperRequest.flatMap { request in
                    self?.wallpaperCache.image(for: request)
                }
                await MainActor.run { [weak self] in
                    self?.beginPresentation(
                        monitor: monitor,
                        viewport: viewport,
                        snapshots: snapshots,
                        wallpaper: wallpaper,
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
    private static var shareableCache: (at: CFAbsoluteTime, windows: [WindowId: SCWindow])?
    private static var shareableLock = NSLock()

    private static func shareableWindows() async throws -> [WindowId: SCWindow] {
        shareableLock.lock()
        if let cached = shareableCache,
            CFAbsoluteTimeGetCurrent() - cached.at < shareableTTL {
            shareableLock.unlock()
            return cached.windows
        }
        shareableLock.unlock()
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        let windows = Dictionary(
            content.windows.map { (WindowId($0.windowID), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        shareableLock.lock()
        shareableCache = (CFAbsoluteTimeGetCurrent(), windows)
        shareableLock.unlock()
        return windows
    }

    private static func withDeadline<T: Sendable>(
        _ seconds: CFTimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(
                    nanoseconds: UInt64(seconds * 1_000_000_000)
                )
                throw ProxyError.captureDeadline
            }
            guard let first = try await group.next() else {
                throw ProxyError.captureDeadline
            }
            group.cancelAll()
            return first
        }
    }

    private static func captureSnapshots(_ entries: [Entry], viewport: Box? = nil) async throws -> [(Entry, CGImage)] {
        let available = try await shareableWindows()
        var windows: [SCWindow] = []
        for entry in entries {
            guard let window = available[entry.id] else {
                throw ProxyError.windowUnavailable(entry.id)
            }
            windows.append(window)
        }
        var results: [(Entry, CGImage)] = []
        results.reserveCapacity(entries.count)
        var misses: [(Entry, SCWindow)] = []
        for (entry, window) in zip(entries, windows) {
            if let viewport, !Self.cacheEligible(entry: entry, viewport: viewport) {
                misses.append((entry, window))
            } else if let image = Self.cachedSnapshot(for: entry.id, current: window.frame.size) {
                results.append((entry, image))
            } else {
                misses.append((entry, window))
            }
        }
        guard !misses.isEmpty else { return results }
        let captured = try await withThrowingTaskGroup(
            of: (Entry, CGImage).self
        ) { group in
            for (entry, window) in misses {
                group.addTask {
                    let image = try await Self.captureWindow(window)
                    return (entry, image)
                }
            }
            var ordered: [(Entry, CGImage)] = []
            ordered.reserveCapacity(misses.count)
            for try await pair in group { ordered.append(pair) }
            return ordered
        }
        let missWindows = Dictionary(misses.map { ($0.0.id, $0.1) }, uniquingKeysWith: { first, _ in first })
        for (entry, image) in captured {
            Self.storeSnapshot(id: entry.id, size: missWindows[entry.id]?.frame.size, image: image)
            results.append((entry, image))
        }
        return results
    }

    private static func captureWindow(_ window: SCWindow) async throws -> CGImage {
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
        return image
    }

    static func cacheEligible(entry: Entry, viewport: Box) -> Bool {
        !entry.from.overlaps(viewport)
    }

    private static let snapshotByteCap = 64 << 20
    private static var snapshotCache: [WindowId: (size: CGSize, image: CGImage, bytes: Int)] = [:]
    private static var snapshotOrder: [WindowId] = []
    private static var snapshotBytes = 0
    private static var snapshotLock = NSLock()

    private static func cachedSnapshot(for id: WindowId, current: CGSize) -> CGImage? {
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

    static func cachedSnapshotImage(for id: WindowId) -> CGImage? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotCache[id]?.image
    }

    private static func storeSnapshot(id: WindowId, size: CGSize?, image: CGImage) {
        let bytes = image.bytesPerRow * image.height
        let stored = size ?? CGSize(width: image.width, height: image.height)
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        if let existing = snapshotCache[id] {
            snapshotBytes -= existing.bytes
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

    static func prewarmSnapshots(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        Task(priority: .utility) {
            _ = try? await Self.withDeadline(0.5) {
                try await Self.captureSnapshots(entries)
            }
        }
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
        presentedPanel?.orderOut(nil)
        presentedPanel = nil
        animatedLayers.removeAll()
        presentedViewport = nil
        isActive = false
        activeToken = nil
        activeRealFrames = nil
        activeCompletion = nil
    }

    private func finishActive() {
        isActive = false
        activeToken = nil
        presentedPanel = nil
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
            CATransaction.setAnimationTimingFunction(
                CAMediaTimingFunction(controlPoints: 0, 0.75, 0.15, 1)
            )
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
        for monitor in monitors {
            let request = wallpaperRequest(for: monitor)
            if let request { _ = wallpaperCache.image(for: request) }
            let panel = panel(for: monitor, cover: monitor.workArea)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            if let view = panel.contentView {
                view.needsDisplay = true
                view.displayIfNeeded()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            for panel in self.panels.values {
                if self.presentedPanel !== panel { panel.orderOut(nil) }
                panel.alphaValue = 1
            }
        }
    }

    func prune(keeping alive: Set<MonitorId>) {
        for (id, panel) in panels where !alive.contains(id) {
            if presentedPanel === panel { presentedPanel = nil }
            panel.orderOut(nil)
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.masksToBounds = true
        panel.contentView = view
        return panel
    }

    private func wallpaperRequest(for monitor: MonitorInfo) -> WallpaperCache.Request? {
        guard let screen = NSScreen.screens.first(where: { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return id == monitor.id
        }) else { return nil }
        return wallpaperCache.request(for: screen)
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
