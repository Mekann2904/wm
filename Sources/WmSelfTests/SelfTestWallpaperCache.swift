@testable import WmCore
import CoreGraphics
import Foundation
import ImageIO

extension SelfTest {
    final class DecodeTally: @unchecked Sendable {
        var count = 0
        var thread: Thread?
    }

    mutating func wallpaperPrewarmRules() {
        let decoded = DispatchSemaphore(value: 0)
        let tally = DecodeTally()
        let cache = WallpaperCache { _, _ in
            tally.count += 1
            tally.thread = Thread.current
            decoded.signal()
            return wallpaperCacheProbeImage()
        }
        let request = WallpaperCache.Request(
            url: URL(fileURLWithPath: "/none/desk.png"),
            modifiedAt: nil,
            pixelSize: CGSize(width: 10, height: 10)
        )
        cache.prewarm(for: request)
        check(decoded.wait(timeout: .now() + 5) == .success, "a prewarm decodes the picture")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(tally.thread != Thread.main, "the prewarm decodes off the calling thread")
        _ = cache.image(for: request)
        check(tally.count == 1, "the picture asked for afterwards comes from the cache")
    }

    mutating func wallpaperCacheRules() {
        check(
            WallpaperCache.pixelSize(width: 1280, height: 832, backingScale: 2) == CGSize(width: 2560, height: 1664),
            "the screen's pixel size is its frame in physical pixels (built-in 2x)"
        )
        check(
            WallpaperCache.pixelSize(width: 1470, height: 957, backingScale: 2) == CGSize(width: 2940, height: 1914),
            "the pixel size follows the frame, not a fixed display size"
        )
        check(
            WallpaperCache.pixelSize(width: 3840, height: 2160, backingScale: 1) == CGSize(width: 3840, height: 2160),
            "non-Retina frames use their raw points"
        )
        check(
            WallpaperCache.pixelSize(width: 0, height: 0, backingScale: 2) == CGSize(width: 0, height: 0),
            "degenerate frames stay degenerate; the bound clamps"
        )
        check(
            WallpaperCache.coverBound(
                sourceWidth: 5120, sourceHeight: 2880, screen: CGSize(width: 2560, height: 1664)
            ) == 2959,
            "a 16:9 picture covering a 16:10 screen decodes to the screen's height"
        )
        check(
            WallpaperCache.coverBound(
                sourceWidth: 3840, sourceHeight: 2160, screen: CGSize(width: 2560, height: 1440)
            ) == 2560,
            "a 16:9 picture covering a 16:9 screen decodes to the screen's width"
        )
        check(
            WallpaperCache.coverBound(
                sourceWidth: 3440, sourceHeight: 1440, screen: CGSize(width: 2560, height: 1440)
            ) == 3440,
            "an ultrawide picture covering a 16:9 screen keeps its width"
        )
        check(
            WallpaperCache.coverBound(sourceWidth: 0, sourceHeight: 0, screen: CGSize(width: 2560, height: 1440)) == 2560,
            "an unknown source size falls back to the screen's longest side"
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
        let cache = WallpaperCache { url, pixels in
            calls.append("\(url.lastPathComponent):\(Int(pixels.width))x\(Int(pixels.height))")
            return marker
        }
        func request(_ name: String, _ stamp: Date?, _ pixels: CGSize) -> WallpaperCache.Request {
            WallpaperCache.Request(
                url: URL(fileURLWithPath: directory + "/" + name),
                modifiedAt: stamp,
                pixelSize: pixels
            )
        }
        let wide = CGSize(width: 2560, height: 1440)
        let tall = CGSize(width: 2560, height: 1664)
        let stamp = Date(timeIntervalSince1970: 1000)
        let first = cache.image(for: request("desk.png", stamp, wide))
        _ = cache.image(for: request("desk.png", stamp, wide))
        _ = cache.image(for: request("desk.png", stamp, tall))
        _ = cache.image(for: request("desk.png", Date(timeIntervalSince1970: 2000), tall))
        let other = cache.image(for: request("other.png", nil, wide))
        check(
            first === marker && other === marker,
            "the cache returns the decoded image itself, not a copy"
        )
        check(
            calls == ["desk.png:2560x1440", "desk.png:2560x1664", "desk.png:2560x1664", "other.png:2560x1440"],
            "same key hits; another screen size and an mtime change re-decode"
        )
        _ = cache.image(for: request("desk.png", Date(timeIntervalSince1970: 2000), wide))
        _ = cache.image(for: request("desk.png", Date(timeIntervalSince1970: 2000), tall))
        check(
            calls.count == 5,
            "two displays sharing a picture each keep their decode (calls \(calls.count))"
        )

        var failedCalls = 0
        let failing = WallpaperCache { _, _ in
            failedCalls += 1
            return nil
        }
        let broken = request("broken.png", nil, wide)
        _ = failing.image(for: broken)
        _ = failing.image(for: broken)
        check(
            failedCalls == 1,
            "decode failures cache like successes (no per-draw re-read of a broken file)"
        )

        var budgetDecodes = 0
        let pictureBytes = (marker?.bytesPerRow ?? 0) * (marker?.height ?? 0)
        let budgeted = WallpaperCache(decode: { _, _ in
            budgetDecodes += 1
            return marker
        }, byteLimit: pictureBytes * 3)
        func rotation(_ index: Int) -> WallpaperCache.Request { request("rotation-\(index).png", nil, wide) }
        check(pictureBytes > 0, "the probe image has a byte size (\(pictureBytes))")
        _ = budgeted.image(for: rotation(1))
        _ = budgeted.image(for: rotation(2))
        _ = budgeted.image(for: rotation(3))
        _ = budgeted.image(for: rotation(1))
        _ = budgeted.image(for: rotation(4))
        _ = budgeted.image(for: rotation(1))
        _ = budgeted.image(for: rotation(3))
        check(budgetDecodes == 4, "pictures in use and newer than the evicted one stay decoded (\(budgetDecodes) decodes)")
        _ = budgeted.image(for: rotation(2))
        check(budgetDecodes == 5, "the least recently used picture decodes again once the budget is passed (\(budgetDecodes) decodes)")

        var clock = Date(timeIntervalSince1970: 10_000)
        var lookups: [String] = []
        let desktop = WallpaperCache.ScreenKey(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), scale: 1)
        let laptop = WallpaperCache.ScreenKey(frame: CGRect(x: 2560, y: -496, width: 2560, height: 1607), scale: 2)
        let memo = WallpaperCache(decode: { _, _ in marker }, now: { clock })
        _ = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, wide)
        }
        let again = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, wide)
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
            again == request("desk.png", stamp, wide) && lookups == ["desktop", "laptop"],
            "a screen resolves its wallpaper file once per interval, a missing one too"
        )
        clock = clock.addingTimeInterval(WallpaperCache.resolveInterval + 0.5)
        _ = memo.request(key: desktop) {
            lookups.append("desktop")
            return request("desk.png", stamp, wide)
        }
        check(
            lookups == ["desktop", "laptop", "desktop"],
            "the interval over, the screen asks again"
        )

        let bigPath = directory + "/big.png"
        wallpaperCacheProbeWritePNG(path: bigPath, width: 4000, height: 2000)
        if let big = WallpaperCache.decode(url: URL(fileURLWithPath: bigPath), pixelSize: CGSize(width: 512, height: 256)) {
            check(
                big.width == 512 && big.height == 256,
                "oversized sources decode directly at the bound, aspect preserved"
            )
        } else {
            check(false, "bounded decode produced an image")
        }
        let smallPath = directory + "/small.png"
        wallpaperCacheProbeWritePNG(path: smallPath, width: 64, height: 32)
        if let small = WallpaperCache.decode(url: URL(fileURLWithPath: smallPath), pixelSize: CGSize(width: 512, height: 256)) {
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
