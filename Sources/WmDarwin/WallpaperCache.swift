import AppKit
import CoreGraphics
import Foundation
import ImageIO
import WmCore

package final class WallpaperCache {
    package struct Request: Equatable {
        let url: URL
        let modifiedAt: Date?
        let pixelSize: CGSize

        package init(url: URL, modifiedAt: Date?, pixelSize: CGSize) {
            self.url = url
            self.modifiedAt = modifiedAt
            self.pixelSize = pixelSize
        }

    }

    /// CGRect is not Hashable under the apple-sdk 14 overlay the Nix build compiles
    /// against, so the frame is kept as its four numbers.
    package struct ScreenKey: Hashable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let scale: CGFloat

        package init(frame: CGRect, scale: CGFloat) {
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

    package static let resolveInterval: TimeInterval = 1
    /// Decoded pictures stay within this budget, the least recently used going first. A rotating
    /// wallpaper otherwise keeps every picture it ever showed decoded.
    static let byteLimit = 32 * 1024 * 1024
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let backingBitmapInfo =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// One decode per picture, until a screen asks for more than the cached image covers: two
    /// displays sharing a picture otherwise keep a full-screen bitmap of it each.
    private struct Key: Hashable {
        let path: String

        init(_ request: Request) {
            path = request.url.path
        }
    }

    private struct Entry {
        let modifiedAt: Date?
        let extent: CGSize
        let image: CGImage?
        let bytes: Int
        var used: UInt64
    }

    private struct Resolution {
        let at: Date
        let request: Request?
    }

    private let decode: (URL, CGSize) -> CGImage?
    private let now: () -> Date
    private let byteLimit: Int
    /// How long a caller gives the decode it finds running before it decodes too.
    private let waitTimeout: () -> TimeInterval
    private var entries: [Key: Entry] = [:]
    private var usedBytes = 0
    private var uses: UInt64 = 0
    private var resolutions: [ScreenKey: Resolution] = [:]
    /// The decodes running, one per picture. A caller that finds one waits for its entry instead
    /// of decoding the same pixels again beside it, which at start cost each picture two decodes.
    private var decoding: [Key: DispatchGroup] = [:]
    /// The pictures a prewarm queued and has not finished; an ask meanwhile queues no second one.
    private var prewarming: Set<Key> = []
    private let lock = UnfairLock()

    package init(
        decode: @escaping (URL, CGSize) -> CGImage? = WallpaperCache.decode(url:pixelSize:),
        now: @escaping () -> Date = Date.init,
        byteLimit: Int = WallpaperCache.byteLimit,
        waitTimeout: @escaping () -> TimeInterval = { 5 }
    ) {
        self.decode = decode
        self.now = now
        self.byteLimit = byteLimit
        self.waitTimeout = waitTimeout
    }

    package func request(for screen: NSScreen) -> Request? {
        request(key: ScreenKey(screen)) { Self.resolve(screen) }
    }

    package func request(key: ScreenKey, resolving resolve: () -> Request?) -> Request? {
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

    /// The picture when it is decoded and covers the request; nil without decoding anything.
    package func cachedImage(for request: Request) -> CGImage? {
        let key = Key(request)
        lock.lock()
        defer { lock.unlock() }
        guard let cached = entries[key], cached.modifiedAt == request.modifiedAt,
            covers(request.pixelSize, cached)
        else { return nil }
        uses &+= 1
        entries[key]?.used = uses
        return cached.image
    }

    package func prewarm(for request: Request) {
        let key = Key(request)
        lock.lock()
        let needed = !prewarming.contains(key)
            && !(entries[key].map { $0.modifiedAt == request.modifiedAt && covers(request.pixelSize, $0) } ?? false)
        if needed { prewarming.insert(key) }
        lock.unlock()
        guard needed else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            defer {
                lock.lock()
                prewarming.remove(key)
                lock.unlock()
            }
            _ = image(for: request)
        }
    }

    package func image(for request: Request) -> CGImage? {
        let key = Key(request)
        while true {
            lock.lock()
            if let cached = entries[key], cached.modifiedAt == request.modifiedAt,
                covers(request.pixelSize, cached)
            {
                uses &+= 1
                entries[key]?.used = uses
                lock.unlock()
                return cached.image
            }
            let extent = Self.extent(
                request.pixelSize,
                covering: entries[key].flatMap { $0.modifiedAt == request.modifiedAt ? $0.extent : nil }
            )
            if let running = decoding[key] {
                lock.unlock()
                // A decode that never ends must not hold the caller: past the deadline it decodes too.
                if running.wait(timeout: .now() + waitTimeout()) == .success { continue }
                lock.lock()
            }
            let done = DispatchGroup()
            done.enter()
            decoding[key] = done
            lock.unlock()

            let startedAt = CFAbsoluteTimeGetCurrent()
            let image = decode(request.url, extent)
            Trace.log("wallpaper decoded \(Trace.ms(startedAt)) size=\(image.map { "\($0.width)x\($0.height)" } ?? "nil")")
            lock.lock()
            if let landed = entries[key], landed.modifiedAt == request.modifiedAt, covers(extent, landed) {
                if decoding[key] === done { decoding[key] = nil }
                lock.unlock()
                done.leave()
                continue
            }
            uses &+= 1
            let entry = Entry(
                modifiedAt: request.modifiedAt, extent: extent, image: image, bytes: Self.bytes(image),
                used: uses
            )
            if let replaced = entries[key] { usedBytes -= replaced.bytes }
            entries[key] = entry
            usedBytes += entry.bytes
            evictOverBudget()
            if decoding[key] === done { decoding[key] = nil }
            lock.unlock()
            done.leave()
            return image
        }
    }

    private static func bytes(_ image: CGImage?) -> Int {
        image.map { $0.bytesPerRow * $0.height } ?? 0
    }

    private func covers(_ extent: CGSize, _ entry: Entry) -> Bool {
        entry.extent.width >= extent.width && entry.extent.height >= extent.height
    }

    /// The extent a decode serves grows to cover every screen that has asked for the picture, so a
    /// second display reuses the first one's image instead of decoding its own.
    private static func extent(_ requested: CGSize, covering cached: CGSize?) -> CGSize {
        guard let cached else { return requested }
        return CGSize(
            width: max(requested.width, cached.width), height: max(requested.height, cached.height)
        )
    }

    /// Releases all decoded wallpapers and cached screen resolutions so an idle daemon holds no
    /// full-display bitmaps.
    package func evictAll() {
        lock.lock()
        entries.removeAll()
        usedBytes = 0
        resolutions.removeAll()
        lock.unlock()
    }

    package var cachedByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return usedBytes
    }

    // Called with the lock held.
    private func evictOverBudget() {
        while usedBytes > byteLimit, entries.count > 1,
            let oldest = entries.min(by: { $0.value.used < $1.value.used })
        {
            entries[oldest.key] = nil
            usedBytes -= oldest.value.bytes
        }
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

    package static func decode(url: URL, pixelSize: CGSize) -> CGImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            var sourceWidth = 0
            var sourceHeight = 0
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) {
                let numberTypeID = CFNumberGetTypeID()
                if let ptr = CFDictionaryGetValue(properties, Unmanaged.passUnretained(kCGImagePropertyPixelWidth).toOpaque()) {
                    let ref = Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
                    if CFGetTypeID(ref) == numberTypeID {
                        var value: Int64 = 0
                        if CFNumberGetValue(unsafeBitCast(ref, to: CFNumber.self), .sInt64Type, &value) {
                            sourceWidth = Int(value)
                        }
                    }
                }
                if let ptr = CFDictionaryGetValue(properties, Unmanaged.passUnretained(kCGImagePropertyPixelHeight).toOpaque()) {
                    let ref = Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
                    if CFGetTypeID(ref) == numberTypeID {
                        var value: Int64 = 0
                        if CFNumberGetValue(unsafeBitCast(ref, to: CFNumber.self), .sInt64Type, &value) {
                            sourceHeight = Int(value)
                        }
                    }
                }
            }
            let bound = coverBound(sourceWidth: sourceWidth, sourceHeight: sourceHeight, screen: pixelSize)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: bound,
            ]
            guard let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return normalizeToBackingFormat(raw)
        }
    }

    /// Re-encodes a decoded wallpaper into sRGB premultiplied BGRA (matching the overlay panel
    /// backing store) and drops the ImageIO source buffer immediately, preventing CoreGraphics from
    /// retaining a second color-converted raster copy alongside the ImageIO allocation.
    private static func normalizeToBackingFormat(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let raw = image.bitmapInfo.rawValue
        let alreadyNormalized = image.bitsPerComponent == 8
            && image.bitsPerPixel == 32
            && raw & CGBitmapInfo.alphaInfoMask.rawValue == CGImageAlphaInfo.premultipliedFirst.rawValue
            && raw & CGBitmapInfo.byteOrderMask.rawValue == CGBitmapInfo.byteOrder32Little.rawValue
            && !image.bitmapInfo.contains(.floatComponents)
            && image.colorSpace == sRGB
        if alreadyNormalized { return image }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: backingBitmapInfo
        ) else { return image }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// The bound a screen's cover asks for, capped at the picture's own longest side, where a decode
    /// stops adding detail.
    package static func coverBound(sourceWidth: Int, sourceHeight: Int, screen: CGSize) -> CGFloat {
        let fallback = max(screen.width, screen.height).rounded(.up)
        guard sourceWidth > 0, sourceHeight > 0 else { return max(fallback, 1) }
        let native = CGFloat(max(sourceWidth, sourceHeight))
        let scale = max(screen.width / CGFloat(sourceWidth), screen.height / CGFloat(sourceHeight))
        return max(min((native * scale).rounded(.up), native), 1)
    }

    package static func pixelSize(width: Double, height: Double, backingScale: Double) -> CGSize {
        let scale = CGFloat(max(backingScale, 1))
        return CGSize(width: (CGFloat(width) * scale).rounded(), height: (CGFloat(height) * scale).rounded())
    }
}
