import AppKit
import Darwin
import Foundation
import ImageIO
import WmCore

import WmWidgets
enum WallpaperAction: String {
    case on, off, toggle
}

final class WallpaperPanelController {
    struct Entry {
        let url: URL
        let path: String
    }

    static let panelWidth: Double = 300

    static let thumbnailMaxPixel: CGFloat = 640

    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var clickMonitors: [Any] = []
    private var entries: [Entry] = []
    private var directory = ""
    private var border = Config.BorderConfig()
    private var monitor: MonitorInfo?
    private var outerGap: Double = 8
    private var isOpen = false
    var excludeFrame: (() -> NSRect?)?
    var onApplied: ((String) -> Void)?

    private let decodeQueue = DispatchQueue(
        label: "wm.wallpaper-decode",
        qos: .userInitiated
    )
    private let applyQueue = DispatchQueue(
        label: "wm.wallpaper-apply",
        qos: .userInitiated
    )

    private let thumbnailsStore = ThumbnailStore()
    private var idlePurgeWork: DispatchWorkItem?
    private static let idleCacheTTL: TimeInterval = 30

    var enabled: Bool { !directory.isEmpty }

    func start() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyFrame()
        }
    }

    func stop() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        closePanel()
        thumbnailsStore.clear()
        removeDismissMonitors()
        destroyPanel()
    }

    func prewarm() {
        // Panel and thumbnails are created on demand when the picker opens.
    }

    func refresh(config: Config, directory newDirectory: String, monitors: [MonitorInfo]) {
        monitor = monitors.first
        outerGap = config.outerGap
        border = config.border
        let directoryChanged = newDirectory != directory
        directory = newDirectory
        guard enabled else {
            closePanel()
            panel?.orderOut(nil)
            return
        }
        guard isOpen else { return }
        if directoryChanged {
            reloadEntries()
            view()?.update(entries: entries, border: border)
        } else {
            view()?.update(border: border)
        }
        applyFrame()
        if directoryChanged {
            resolveCurrentWallpaper()
            decodeThumbnails()
        }
    }

    @discardableResult
    func setWallpaper(_ action: WallpaperAction) -> Bool {
        guard enabled else { return false }
        switch action {
        case .on:
            openPanel()
        case .off:
            closePanel()
        case .toggle:
            isOpen ? closePanel() : openPanel()
        }
        return true
    }

    private func openPanel() {
        guard !isOpen else { return }
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        reloadEntries()
        let view = ensurePanel()
        view.update(entries: entries, border: border)
        resolveCurrentWallpaper()
        applyFrame()
        panel?.orderFrontRegardless()
        isOpen = true
        installDismissMonitors()
        decodeThumbnails()
        wallpaperLog("open count=\(entries.count)")
    }

    private func closePanel() {
        guard isOpen else { return }
        isOpen = false
        removeDismissMonitors()
        thumbnailsStore.close()
        destroyPanel()
        scheduleIdlePurge()
        wallpaperLog("close")
    }

    private func destroyPanel() {
        view()?.clearThumbnails()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    private func scheduleIdlePurge() {
        idlePurgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen else { return }
            self.idlePurgeWork = nil
            self.thumbnailsStore.clear()
            malloc_zone_pressure_relief(nil, 0)
        }
        idlePurgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleCacheTTL, execute: work)
    }

    /// The monitor objects themselves are kept: `as Any` on the optional result boxed the
    /// optional, not the monitor, so what `removeMonitor` received was no monitor. (Dec 18)
    private func installDismissMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.dismissForOutsideClick()
        }) {
            clickMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.dismissForOutsideClick()
            return event
        }) {
            clickMonitors.append(monitor)
        }
    }

    private func removeDismissMonitors() {
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        clickMonitors.removeAll()
    }

    private func dismissForOutsideClick() {
        guard isOpen, let panel else { return }
        let point = NSEvent.mouseLocation
        if let exclude = excludeFrame?(), exclude.insetBy(dx: -2, dy: -2).contains(point) {
            return
        }
        if !panel.frame.insetBy(dx: -2, dy: -2).contains(point) {
            closePanel()
        }
    }

    static func panelFrame(
        workArea: Box,
        outerGap: Double,
        width: Double,
        height: Double
    ) -> Box {
        let gap = max(outerGap, 0)
        let available = max(workArea.height - gap * 2, 1)
        return Box(
            x: workArea.x + gap,
            y: workArea.y + gap,
            width: width,
            height: min(max(height, 1), available)
        )
    }

    static func imageFileNames(from filenames: [String]) -> [String] {
        let extensions: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "webp", "bmp", "gif", "avif"]
        return filenames
            .filter { name in
                guard !name.hasPrefix(".") else { return false }
                let ext = (name as NSString).pathExtension.lowercased()
                return !ext.isEmpty && extensions.contains(ext)
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func sameWallpaper(_ listed: String, _ current: String?) -> Bool {
        guard let current, !listed.isEmpty, !current.isEmpty else { return false }
        if listed == current { return true }
        return normalizedPath(listed) == normalizedPath(current)
    }

    static func sameWallpaper(_ listed: String, normalizedCurrent: String) -> Bool {
        guard !listed.isEmpty, !normalizedCurrent.isEmpty else { return false }
        if listed == normalizedCurrent { return true }
        return normalizedPath(listed) == normalizedCurrent
    }

    static func normalizePath(_ path: String) -> String {
        normalizedPath(path)
    }

    static func applyScriptArguments(path: String) -> [String] {
        [
            "-e", "on run argv",
            "-e", "set imageFile to POSIX file (item 1 of argv)",
            "-e", "tell application \"System Events\" to repeat with desktopItem in desktops",
            "-e", "set picture of desktopItem to imageFile",
            "-e", "end repeat",
            "-e", "end run",
            path,
        ]
    }

    private static let thumbnailColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let thumbnailBitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    static func decodeThumbnail(url: URL, maxPixel: CGFloat) -> NSImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let width = raw.width
            let height = raw.height
            guard width > 0, height > 0,
                let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: thumbnailColorSpace,
                    bitmapInfo: thumbnailBitmapInfo
                )
            else {
                return NSImage(cgImage: raw, size: NSSize(width: width, height: height))
            }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
            let image = context.makeImage() ?? raw
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
    }

    private func view() -> WallpaperPanelView? {
        panel?.contentView as? WallpaperPanelView
    }

    private func ensurePanel() -> WallpaperPanelView {
        if let view = view() { return view }
        let picker = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        picker.isOpaque = false
        picker.backgroundColor = .clear
        picker.level = .floating
        picker.hasShadow = false
        picker.hidesOnDeactivate = false
        picker.colorSpace = .sRGB
        picker.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let content = WallpaperPanelView(frame: .zero)
        content.onPick = { [weak self] index in
            self?.applyEntry(at: index)
        }
        picker.contentView = content
        panel = picker
        return content
    }

    private func reloadEntries() {
        entries = []
        guard !directory.isEmpty else { return }
        let expanded = (directory as NSString).expandingTildeInPath
        let names = (try? FileManager.default.contentsOfDirectory(atPath: expanded)) ?? []
        entries = WallpaperPanelController.imageFileNames(from: names).map { name in
            let url = URL(fileURLWithPath: expanded).appendingPathComponent(name)
            return Entry(url: url, path: url.path)
        }
    }

    private func applyFrame() {
        guard let monitor, let view = view() else { return }
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let box = WallpaperPanelController.panelFrame(
            workArea: monitor.workArea,
            outerGap: outerGap,
            width: WallpaperPanelController.panelWidth,
            height: Double(view.listedContentHeight)
        )
        let rect = NSRect(
            x: CGFloat(box.x),
            y: primaryMaxY - CGFloat(box.y + box.height),
            width: CGFloat(box.width),
            height: CGFloat(box.height)
        )
        panel?.setFrame(rect, display: false)
    }

    private func resolveCurrentWallpaper() {
        let current = NSScreen.screens.first.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }?.path
        view()?.setCurrent(path: current)
    }

    private func decodeThumbnails() {
        let generation = thumbnailsStore.beginListing(Set(entries.map(\.path)))
        let maxPixel = WallpaperPanelController.thumbnailMaxPixel
        for entry in entries {
            // The cached card shows at once; whether its file changed is read off the main thread
            // (Dec 18: one stat per file on the main thread at every open).
            if let image = thumbnailsStore.image(for: entry.path) {
                view()?.setThumbnail(path: entry.path, image: image)
            }
            decodeQueue.async { [weak self] in
                // A listing that ended while this decode was queued behind others is not decoded
                // (Dec 18: the decodes of a panel opened and closed ran to their end).
                guard let self, self.thumbnailsStore.generation == generation else { return }
                let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: entry.path))?[.modificationDate] as? Date
                if self.thumbnailsStore.isCurrent(entry.path, modifiedAt: modifiedAt) { return }
                let image = WallpaperPanelController.decodeThumbnail(url: entry.url, maxPixel: maxPixel)
                DispatchQueue.main.async {
                    let thumbnail = ThumbnailStore.Thumbnail(modifiedAt: modifiedAt, image: image)
                    guard self.isOpen,
                        self.thumbnailsStore.keep(thumbnail, for: entry.path, generation: generation),
                        let image
                    else { return }
                    self.view()?.setThumbnail(path: entry.path, image: image)
                }
            }
        }
    }

    private func applyEntry(at index: Int) {
        guard entries.indices.contains(index) else { return }
        let entry = entries[index]
        wallpaperLog("apply \(entry.path)")
        applyQueue.async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = WallpaperPanelController.applyScriptArguments(path: entry.path)
            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            // The script's result is not read: a pipe nobody reads fills at 64 KB and blocks
            // the script. (Dec 18)
            process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async {
                    self?.wallpaperLog("apply launch failed: \(error.localizedDescription)")
                }
                return
            }
            let message = String(
                data: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            process.waitUntilExit()
            DispatchQueue.main.async {
                guard process.terminationStatus == 0 else {
                    self?.wallpaperLog(
                        "apply failed status=\(process.terminationStatus) \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
                    )
                    return
                }
                self?.wallpaperLog("applied \(entry.path)")
                self?.closePanel()
                self?.onApplied?(entry.path)
            }
        }
    }

    func wallpaperLog(_ message: String) {
        FileHandle.standardError.write(
            Data("[wm] wallpaper: \(message)\n".utf8)
        )
    }
}

final class WallpaperPanelView: NSView {
    var onPick: ((Int) -> Void)?

    private(set) var entries: [WallpaperPanelController.Entry] = []
    private(set) var thumbnails: [String: NSImage] = [:]

    // A thumbnail of an entry the view no longer lists is released with the listing (Dec 18).
    private func releaseUnlistedThumbnails() {
        let listed = Set(entries.map(\.path))
        thumbnails = thumbnails.filter { listed.contains($0.key) }
    }

    func clearThumbnails() {
        thumbnails.removeAll()
        entries.removeAll()
    }
    private var currentPath: String?
    private(set) var currentIndex: Int?
    private var border = Config.BorderConfig()
    private var scrollOffset: CGFloat = 0
    private var hoveredIndex: Int?

    override var isFlipped: Bool { true }

    static let padding: CGFloat = 12
    static let thumbnailHeight: CGFloat = 150
    static let rowGap: CGFloat = 12
    static var rowHeight: CGFloat { thumbnailHeight + rowGap }
    static let emptyStateLineHeight: CGFloat = 13

    static func contentHeight(entryCount: Int) -> CGFloat {
        guard entryCount > 0 else { return padding * 2 + emptyStateLineHeight }
        return padding * 2 + CGFloat(entryCount) * rowHeight - rowGap
    }

    static func clampedScrollOffset(
        offset: CGFloat,
        contentHeight: CGFloat,
        viewHeight: CGFloat
    ) -> CGFloat {
        guard contentHeight > viewHeight else { return 0 }
        return min(max(offset, 0), contentHeight - viewHeight)
    }

    static func thumbnailRect(index: Int, viewWidth: CGFloat) -> CGRect {
        CGRect(
            x: padding,
            y: padding + CGFloat(index) * rowHeight,
            width: max(viewWidth - padding * 2, 1),
            height: thumbnailHeight
        )
    }

    static func rowIndex(
        at point: CGPoint,
        viewWidth: CGFloat,
        offset: CGFloat,
        entryCount: Int
    ) -> Int? {
        guard point.x >= 0, point.x <= viewWidth else { return nil }
        let y = point.y + offset
        guard y >= padding else { return nil }
        let index = Int((y - padding) / rowHeight)
        guard index >= 0, index < entryCount else { return nil }
        let rowY = padding + CGFloat(index) * rowHeight
        guard y < rowY + thumbnailHeight else { return nil }
        return index
    }

    func update(entries: [WallpaperPanelController.Entry], border config: Config.BorderConfig) {
        self.entries = entries
        self.border = config
        releaseUnlistedThumbnails()
        scrollOffset = 0
        hoveredIndex = nil
        refreshCurrent()
        needsDisplay = true
    }

    func update(border config: Config.BorderConfig) {
        self.border = config
        needsDisplay = true
    }

    func setCurrent(path: String?) {
        currentPath = path
        refreshCurrent()
        needsDisplay = true
    }

    /// The current card is found here, when the entries or the path change: a draw resolves no
    /// path. (Dec 18: every card resolved both paths on every draw.)
    private func refreshCurrent() {
        guard let currentPath, !currentPath.isEmpty else {
            currentIndex = nil
            return
        }
        if let exact = entries.firstIndex(where: { $0.path == currentPath }) {
            currentIndex = exact
            return
        }
        let normalized = WallpaperPanelController.normalizePath(currentPath)
        currentIndex = entries.firstIndex {
            WallpaperPanelController.sameWallpaper($0.path, normalizedCurrent: normalized)
        }
    }

    func setThumbnail(path: String, image: NSImage) {
        thumbnails[path] = image
        guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
        let thumbnail = WallpaperPanelView.thumbnailRect(index: index, viewWidth: bounds.width)
        guard thumbnail.maxY >= scrollOffset, thumbnail.minY <= scrollOffset + bounds.height else {
            return
        }
        needsDisplay = true
    }

    var listedContentHeight: CGFloat {
        WallpaperPanelView.contentHeight(entryCount: entries.count)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = WallpaperPanelView.rowIndex(
            at: point,
            viewWidth: bounds.width,
            offset: scrollOffset,
            entryCount: entries.count
        ) else { return }
        onPick?(index)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !event.scrollingDeltaY.isZero, listedContentHeight > bounds.height else { return }
        scrollOffset = WallpaperPanelView.clampedScrollOffset(
            offset: scrollOffset - event.scrollingDeltaY,
            contentHeight: listedContentHeight,
            viewHeight: bounds.height
        )
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = WallpaperPanelView.rowIndex(
            at: point,
            viewWidth: bounds.width,
            offset: scrollOffset,
            entryCount: entries.count
        )
        if index != hoveredIndex {
            hoveredIndex = index
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        context.addPath(
            CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        )
        context.fillPath()
        guard !entries.isEmpty else {
            drawLabel(text: "壁紙がありません", rect: bounds.insetBy(dx: 12, dy: 12), alpha: 0.6)
            return
        }

        context.saveGState()
        context.translateBy(x: 0, y: -scrollOffset)
        for (index, entry) in entries.enumerated() {
            let thumbnail = WallpaperPanelView.thumbnailRect(index: index, viewWidth: bounds.width)
            guard thumbnail.maxY >= scrollOffset,
                thumbnail.minY <= scrollOffset + bounds.height
            else { continue }

            if hoveredIndex == index {
                context.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
                context.addPath(
                    CGPath(
                        roundedRect: thumbnail.insetBy(dx: -4, dy: -4),
                        cornerWidth: 10,
                        cornerHeight: 10,
                        transform: nil
                    )
                )
                context.fillPath()
            }

            let current = index == currentIndex
            if let image = thumbnails[entry.path] {
                drawThumbnail(image, in: thumbnail, context: context)
            } else {
                context.setFillColor(NSColor.white.withAlphaComponent(0.06).cgColor)
                context.addPath(
                    CGPath(roundedRect: thumbnail, cornerWidth: 8, cornerHeight: 8, transform: nil)
                )
                context.fillPath()
            }
            BorderDrawing.drawBorder(
                border,
                active: current,
                radius: 8,
                scale: 1,
                in: context,
                rect: thumbnail
            )
        }
        context.restoreGState()
    }

    private func drawThumbnail(_ image: NSImage, in rect: CGRect, context: CGContext) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let fitted = CGRect(
            x: rect.midX - drawn.width / 2,
            y: rect.midY - drawn.height / 2,
            width: drawn.width,
            height: drawn.height
        )
        context.saveGState()
        context.addPath(
            CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        )
        context.clip()
        image.draw(in: fitted)
        context.restoreGState()
    }

    private func drawLabel(text: String, rect: CGRect, alpha: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ]
        let line = NSAttributedString(string: text, attributes: attributes)
        let textSize = line.size()
        let origin = NSPoint(
            x: rect.midX - min(textSize.width, rect.width) / 2,
            y: rect.minY + (rect.height - textSize.height) / 2
        )
        let clipping = CGRect(x: rect.minX, y: rect.minY - 2, width: rect.width, height: rect.height + 4)
        NSGraphicsContext.current?.saveGraphicsState()
        clipping.clip()
        line.draw(at: origin)
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

/// What the picker remembers of the thumbnails it decoded, and the listing they belong to.
final class ThumbnailStore {
    struct Thumbnail {
        let modifiedAt: Date?
        let image: NSImage?
    }

    private let lock = NSLock()
    private var stored: [String: Thumbnail] = [:]
    private var storedGeneration = 0

    /// The listing the decodes run for; a decode made for an earlier one is late.
    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedGeneration
    }

    var images: [String: Thumbnail] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// The thumbnail decoded from the file as it stood at `modifiedAt`, when there is one.
    func cached(_ path: String, modifiedAt: Date?) -> Thumbnail? {
        lock.lock()
        defer { lock.unlock() }
        guard let thumbnail = stored[path], thumbnail.modifiedAt == modifiedAt else { return nil }
        return thumbnail
    }

    /// The image last decoded for `path`, whatever its file is now: the card shows it at once.
    func image(for path: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        return stored[path]?.image
    }

    /// Whether the file at `path` still is the one its thumbnail was decoded from.
    func isCurrent(_ path: String, modifiedAt: Date?) -> Bool {
        cached(path, modifiedAt: modifiedAt) != nil
    }

    /// The picker closed: the decodes of its listing are late.
    func close() {
        lock.lock()
        defer { lock.unlock() }
        storedGeneration &+= 1
    }

    /// Releases all cached thumbnails once the picker stays idle.
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        stored.removeAll()
        storedGeneration &+= 1
    }

    /// A listing of `paths` opens; answers its generation. A thumbnail of a file the listing no
    /// longer names is released (Dec 18: a deleted file or another directory kept it for ever).
    func beginListing(_ paths: Set<String>) -> Int {
        lock.lock()
        defer { lock.unlock() }
        stored = stored.filter { paths.contains($0.key) }
        storedGeneration &+= 1
        return storedGeneration
    }

    /// Keeps a thumbnail decoded for `generation`; false when that listing ended.
    func keep(_ thumbnail: Thumbnail, for path: String, generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard storedGeneration == generation else { return false }
        stored[path] = thumbnail
        return true
    }
}
