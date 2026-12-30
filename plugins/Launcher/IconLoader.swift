import Cocoa

// MARK: - Icon loading

/// Loads app icons off the main thread with an in-memory cache. NSImage work
/// (file I/O + decoding + template rendering) is the single slowest part of
/// naive list building, so it never happens on the main thread here.
final class IconLoader {
    static let shared = IconLoader()

    private static let iconColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let iconBitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    static let maxPrefetchCount = maxVisibleRows * 2

    private let queue = DispatchQueue(label: "mac-launcher.icons", qos: .userInteractive)
    private let cache: NSCache<NSString, NSImage>

    private init() {
        cache = NSCache()
        // Icons are rasterized to 2x display pixels (64x64 BGRA = 16 KB each),
        // dropping the multi-resolution NSISIconImageRep sets that otherwise
        // retain megabytes of AppKit/CoreUI metadata across 100+ apps.
        cache.countLimit = 48
        cache.totalCostLimit = 2 * 1024 * 1024
    }

    static func rasterize(_ source: NSImage, pointSize: CGFloat = iconSize) -> NSImage {
        let pixelSide = max(Int((pointSize * 2).rounded()), 1)
        guard let context = CGContext(
            data: nil,
            width: pixelSide,
            height: pixelSide,
            bitsPerComponent: 8,
            bytesPerRow: pixelSide * 4,
            space: iconColorSpace,
            bitmapInfo: iconBitmapInfo
        ) else {
            let copy = NSImage(size: NSSize(width: pointSize, height: pointSize))
            return copy
        }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(
            in: NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = context.makeImage() else {
            return NSImage(size: NSSize(width: pointSize, height: pointSize))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }

    private func loadSync(_ path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        let icon: NSImage = autoreleasepool {
            let raw = NSWorkspace.shared.icon(forFile: path)
            return Self.rasterize(raw, pointSize: iconSize)
        }
        let pixelSide = max(Int((iconSize * 2).rounded()), 1)
        let cost = pixelSide * pixelSide * 4
        cache.setObject(icon, forKey: path as NSString, cost: cost)
        return icon
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    /// Sets a placeholder immediately, then fills the view once the icon is
    /// decoded. The view's identifier is used as a token so a recycled row
    /// never receives an icon for a previous entry.
    func load(path: String, into view: NSImageView, placeholder: NSImage?) {
        view.identifier = NSUserInterfaceItemIdentifier(path)
        if let cached = cache.object(forKey: path as NSString) {
            view.image = cached
            return
        }
        view.image = placeholder
        queue.async { [weak self] in
            guard let self else { return }
            let icon = self.loadSync(path)
            DispatchQueue.main.async {
                guard view.identifier?.rawValue == path else { return }
                view.image = icon
            }
        }
    }

    /// Warms the cache for the initial visible slice off the main thread so
    /// the first paint of visible rows is already a cache hit without decoding
    /// icons for off-screen apps.
    func prefetch(paths: [String]) {
        let slice = Array(paths.prefix(Self.maxPrefetchCount))
        guard !slice.isEmpty else { return }
        queue.async { [weak self] in
            slice.forEach { _ = self?.loadSync($0) }
        }
    }

    static var placeholderIcon: NSImage? = {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: iconSize * 0.8,
            weight: .regular
        )
        return NSImage(
            systemSymbolName: "app",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
    }()
}
