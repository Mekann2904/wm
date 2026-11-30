@testable import WmCore
import CoreGraphics
import Foundation
import ImageIO

extension SelfTest {
    mutating func wallpaperCacheRules() {
        check(
            WallpaperCache.maxPixelSize(width: 1280, height: 832, backingScale: 2) == 2560,
            "bound is the monitor's longest side in physical pixels (built-in 2x)"
        )
        check(
            WallpaperCache.maxPixelSize(width: 1470, height: 957, backingScale: 2) == 2940,
            "bound follows the frame, not a fixed display size"
        )
        check(
            WallpaperCache.maxPixelSize(width: 3840, height: 2160, backingScale: 1) == 3840,
            "non-Retina frames use their raw points"
        )
        check(
            WallpaperCache.maxPixelSize(width: 0, height: 0, backingScale: 2) == 1,
            "degenerate frames clamp to a 1px bound"
        )

        let directory = NSTemporaryDirectory() + "/wallpaper-cache-selftest-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(atPath: directory) }

        var calls: [String] = []
        let marker = wallpaperCacheProbeImage()
        check(marker != nil, "the probe image builds")
        let cache = WallpaperCache { url, bound in
            calls.append("\(url.lastPathComponent):\(Int(bound))")
            return marker
        }
        func request(_ name: String, _ stamp: Date?, _ bound: CGFloat) -> WallpaperCache.Request {
            WallpaperCache.Request(
                url: URL(fileURLWithPath: directory + "/" + name),
                modifiedAt: stamp,
                maxPixelSize: bound
            )
        }
        let stamp = Date(timeIntervalSince1970: 1000)
        let first = cache.image(for: request("desk.png", stamp, 2560))
        _ = cache.image(for: request("desk.png", stamp, 2560))
        _ = cache.image(for: request("desk.png", stamp, 1280))
        _ = cache.image(for: request("desk.png", stamp, 3840))
        _ = cache.image(for: request("desk.png", Date(timeIntervalSince1970: 2000), 3840))
        let other = cache.image(for: request("other.png", nil, 2560))
        check(
            first === marker && other === marker,
            "the cache returns the decoded image itself, not a copy"
        )
        check(
            calls == ["desk.png:2560", "desk.png:3840", "desk.png:3840", "other.png:2560"],
            "same key hits, smaller bound hits, larger bound and mtime change re-decode"
        )

        var failedCalls = 0
        let failing = WallpaperCache { _, _ in
            failedCalls += 1
            return nil
        }
        let broken = request("broken.png", nil, 2560)
        _ = failing.image(for: broken)
        _ = failing.image(for: broken)
        check(
            failedCalls == 1,
            "decode failures cache like successes (no per-draw re-read of a broken file)"
        )

        var clock = Date(timeIntervalSince1970: 10_000)
        var lookups: [String] = []
        let desktop = WallpaperCache.ScreenKey(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), scale: 1)
        let laptop = WallpaperCache.ScreenKey(frame: CGRect(x: 2560, y: -496, width: 2560, height: 1607), scale: 2)
        let memo = WallpaperCache(decode: { _, _ in marker }, now: { clock })
        _ = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, 2560)
        }
        let again = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, 2560)
        }
        _ = memo.request(key: laptop) {
            lookups.append("laptop")
            return nil
        }
        _ = memo.request(key: laptop) {
            lookups.append("laptop")
            return nil
        }
        check(
            again == request("desk.png", stamp, 2560) && lookups == ["desktop", "laptop"],
            "a screen resolves its wallpaper file once per interval, a missing one too"
        )
        clock = clock.addingTimeInterval(WallpaperCache.resolveInterval + 0.5)
        _ = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, 2560)
        }
        check(
            lookups == ["desktop", "laptop", "desktop"],
            "the interval over, the screen asks again"
        )

        let bigPath = directory + "/big.png"
        wallpaperCacheProbeWritePNG(path: bigPath, width: 4000, height: 2000)
        if let big = WallpaperCache.decode(url: URL(fileURLWithPath: bigPath), maxPixelSize: 512) {
            check(
                big.width == 512 && big.height == 256,
                "oversized sources decode directly at the bound, aspect preserved"
            )
        } else {
            check(false, "bounded decode produced an image")
        }
        let smallPath = directory + "/small.png"
        wallpaperCacheProbeWritePNG(path: smallPath, width: 64, height: 32)
        if let small = WallpaperCache.decode(url: URL(fileURLWithPath: smallPath), maxPixelSize: 512) {
            check(
                small.width == 64 && small.height == 32,
                "sources within the bound decode at native size (no upscale)"
            )
        } else {
            check(false, "small decode produced an image")
        }
    }
}

private func wallpaperCacheProbeImage(width: Int = 1, height: Int = 1) -> CGImage? {
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    return context.makeImage()
}

private func wallpaperCacheProbeWritePNG(path: String, width: Int, height: Int) {
    guard
        let image = wallpaperCacheProbeImage(width: width, height: height),
        let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL,
            "public.png" as CFString,
            1,
            nil
        )
    else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}
