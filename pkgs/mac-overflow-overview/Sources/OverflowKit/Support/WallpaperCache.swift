import AppKit
import CoreGraphics
import Foundation
import ImageIO

final class WallpaperCache {
    struct Request {
        let url: URL
        let modifiedAt: Date?
        let maxPixelSize: CGFloat
    }

    private struct Entry {
        let modifiedAt: Date?
        let maxPixelSize: CGFloat
        let image: CGImage?
    }

    private let decode: (URL, CGFloat) -> CGImage?
    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    init(decode: @escaping (URL, CGFloat) -> CGImage? = WallpaperCache.decode(url:maxPixelSize:)) {
        self.decode = decode
    }

    func request(for screen: NSScreen) -> Request? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return Request(
            url: url,
            modifiedAt: modifiedAt,
            maxPixelSize: Self.maxPixelSize(
                width: screen.frame.width,
                height: screen.frame.height,
                backingScale: screen.backingScaleFactor
            )
        )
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
