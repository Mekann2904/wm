import AppKit
import CoreGraphics
import Foundation
import ImageIO

final class WallpaperCache {
    struct Request: Equatable {
        let url: URL
        let modifiedAt: Date?
        let pixelSize: CGSize
    }

    /// CGRect is not Hashable under the apple-sdk 14 overlay the Nix build compiles
    /// against, so the frame is kept as its four numbers.
    struct ScreenKey: Hashable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let scale: CGFloat

        init(frame: CGRect, scale: CGFloat) {
            x = frame.origin.x
            y = frame.origin.y
            width = frame.width
            height = frame.height
            self.scale = scale
        }

        init(_ screen: NSScreen) {
            self.init(frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }

    static let resolveInterval: TimeInterval = 1

    /// One decode per picture and screen size: two displays sharing a picture
    /// keep an image each instead of decoding it again on every lookup.
    private struct Key: Hashable {
        let path: String
        let width: Double
        let height: Double

        init(_ request: Request) {
            path = request.url.path
            width = request.pixelSize.width
            height = request.pixelSize.height
        }
    }

    private struct Entry {
        let modifiedAt: Date?
        let image: CGImage?
    }

    private struct Resolution {
        let at: Date
        let request: Request?
    }

    private let decode: (URL, CGSize) -> CGImage?
    private let now: () -> Date
    private var entries: [Key: Entry] = [:]
    private var resolutions: [ScreenKey: Resolution] = [:]
    private let lock = NSLock()

    init(
        decode: @escaping (URL, CGSize) -> CGImage? = WallpaperCache.decode(url:pixelSize:),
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

    func prewarm(for request: Request) {
        DispatchQueue.global(qos: .utility).async { [self] in
            _ = image(for: request)
        }
    }

    func image(for request: Request) -> CGImage? {
        let key = Key(request)
        lock.lock()
        if let cached = entries[key], cached.modifiedAt == request.modifiedAt {
            lock.unlock()
            return cached.image
        }
        lock.unlock()

        let startedAt = CFAbsoluteTimeGetCurrent()
        let image = decode(request.url, request.pixelSize)
        Trace.log("wallpaper decoded \(Trace.ms(startedAt)) size=\(image.map { "\($0.width)x\($0.height)" } ?? "nil")")
        lock.lock()
        entries[key] = Entry(modifiedAt: request.modifiedAt, image: image)
        lock.unlock()
        return image
    }

    private static func resolve(_ screen: NSScreen) -> Request? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return Request(
            url: url,
            modifiedAt: modifiedAt,
            pixelSize: pixelSize(
                width: screen.frame.width,
                height: screen.frame.height,
                backingScale: screen.backingScaleFactor
            )
        )
    }

    static func decode(url: URL, pixelSize: CGSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let bound = coverBound(sourceWidth: sourceWidth, sourceHeight: sourceHeight, screen: pixelSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: bound,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func coverBound(sourceWidth: Int, sourceHeight: Int, screen: CGSize) -> CGFloat {
        let fallback = max(screen.width, screen.height).rounded(.up)
        guard sourceWidth > 0, sourceHeight > 0 else { return max(fallback, 1) }
        let scale = max(screen.width / CGFloat(sourceWidth), screen.height / CGFloat(sourceHeight))
        return max((CGFloat(max(sourceWidth, sourceHeight)) * scale).rounded(.up), 1)
    }

    static func pixelSize(width: Double, height: Double, backingScale: Double) -> CGSize {
        let scale = CGFloat(max(backingScale, 1))
        return CGSize(width: (CGFloat(width) * scale).rounded(), height: (CGFloat(height) * scale).rounded())
    }
}
