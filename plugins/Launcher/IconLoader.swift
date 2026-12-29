import Cocoa

// MARK: - Icon loading

/// Loads app icons off the main thread with an in-memory cache. NSImage work
/// (file I/O + decoding + template rendering) is the single slowest part of
/// naive list building, so it never happens on the main thread here.
final class IconLoader {
    static let shared = IconLoader()

    private let queue = DispatchQueue(label: "mac-launcher.icons", qos: .userInteractive)
    private let cache: NSCache<NSString, NSImage>

    private init() {
        cache = NSCache()
        // 32pt icons decode to ~4KB each; 32MB covers thousands of apps.
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    private func loadSync(_ path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: iconSize, height: iconSize)
        let cost = Int(iconSize * iconSize * 4)
        cache.setObject(icon, forKey: path as NSString, cost: cost)
        return icon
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

    /// Warms the cache for every entry; runs entirely off the main thread so
    /// the first paint of each row is already a cache hit in most cases.
    func prefetch(paths: [String]) {
        queue.async { [weak self] in
            paths.forEach { _ = self?.loadSync($0) }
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
