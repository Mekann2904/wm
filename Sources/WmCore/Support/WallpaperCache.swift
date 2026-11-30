import AppKit
import CoreGraphics
import Foundation
import ImageIO

final class WallpaperCache {
    struct Request: Equatable {
        let url: URL
        let modifiedAt: Date?
        let maxPixelSize: CGFloat
    }

    struct ScreenKey: Hashable {
        let frame: CGRect
        let scale: CGFloat

        init(frame: CGRect, scale: CGFloat) {
            self.frame = frame
            self.scale = scale
        }

        init(_ screen: NSScreen) {
            self.init(frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }

    static let resolveInterval: TimeInterval = 1

    private struct Entry {
        let modifiedAt: Date?
        let maxPixelSize: CGFloat
        let image: CGImage?
    }

    private struct Resolution {
        let at: Date
        let request: Request?
    }

    private let decode: (URL, CGFloat) -> CGImage?
    private let now: () -> Date
    private var entries: [String: Entry] = [:]
    private var resolutions: [ScreenKey: Resolution] = [:]
    private let lock = NSLock()

    init(
        decode: @escaping (URL, CGFloat) -> CGImage? = WallpaperCache.decode(url:maxPixelSize:),
        now: @escaping () -> Date = Date.init
    ) {
        self.decode = decode
        self.now = now
    }

    func request(for screen: NSScreen) -> Request? {
        request(key: ScreenKey(screen)) { Self.resolve(screen) }
    }

    func request(key: ScreenKey, resolving resolve: () -> Request?) -> Request? {
        let time = now()
        lock.lock()
        if let hit = resolutions[key], time.timeIntervalSince(hit.at) < Self.resolveInterval {
            lock.unlock()
            return hit.request
        }
        lock.unlock()
        let request = resolve()
        lock.lock()
        resolutions[key] = Resolution(at: time, request: request)
        lock.unlock()
        return request
    }

    func image(for request: Request) -> CGImage? {
        let path = request.url.path
        let bound = max(1, request.maxPixelSize)
        lock.lock()
        if let cached = entries[path], cached.modifiedAt == request.modifiedAt,
            cached.maxPixelSize >= bound
        {
            lock.unlock()
            return cached.image
        }
        lock.unlock()

        let image = decode(request.url, bound)
        lock.lock()
        entries[path] = Entry(modifiedAt: request.modifiedAt, maxPixelSize: bound, image: image)
        lock.unlock()
        return image
    }

    private static func resolve(_ screen: NSScreen) -> Request? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return Request(
            url: url,
            modifiedAt: modifiedAt,
            maxPixelSize: maxPixelSize(
                width: screen.frame.width,
                height: screen.frame.height,
                backingScale: screen.backingScaleFactor
            )
        )
    }

    static func decode(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func maxPixelSize(width: Double, height: Double, backingScale: Double) -> CGFloat {
        max(max(width, height) * max(backingScale, 1), 1)
    }
}
