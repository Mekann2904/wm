import CoreGraphics
import Foundation
import ImageIO
import WmCore
import WmDarwin
import WmKernel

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
        check(tally.thread != Thread.main, "the prewarm decodes off the calling thread")
        _ = cache.image(for: request)
        check(tally.count == 1, "the picture asked for afterwards comes from the cache")
    }

    mutating func wallpaperPrewarmDecodesOnce() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        let tally = DecodeTally()
        let cache = WallpaperCache { _, _ in
            tally.count += 1
            started.signal()
            release.wait()
            return wallpaperCacheProbeImage()
        }
        let request = WallpaperCache.Request(
            url: URL(fileURLWithPath: "/none/desk.png"),
            modifiedAt: nil,
            pixelSize: CGSize(width: 10, height: 10)
        )
        cache.prewarm(for: request)
        check(started.wait(timeout: .now() + 5) == .success, "the prewarm's decode starts")
        DispatchQueue.global().async {
            _ = cache.image(for: request)
            returned.signal()
        }
        check(
            returned.wait(timeout: .now() + 0.2) == .timedOut,
            "a caller waits for the running decode instead of racing it"
        )
        release.signal()
        check(returned.wait(timeout: .now() + 5) == .success, "the caller returns once the decode is done")
        _ = cache.image(for: request)
        check(tally.count == 1, "a picture asked for while its prewarm decodes is decoded once (\(tally.count))")
    }

    mutating func wallpaperCacheReleasesEveryWaiter() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let returned = DispatchGroup()
        let lock = NSLock()
        var decodes = 0
        let cache = WallpaperCache { _, _ in
            lock.lock()
            decodes += 1
            let first = decodes == 1
            lock.unlock()
            if first {
                started.signal()
                release.wait()
            }
            return wallpaperCacheProbeImage()
        }
        let request = WallpaperCache.Request(
            url: URL(fileURLWithPath: "/none/shared.png"),
            modifiedAt: nil,
            pixelSize: CGSize(width: 10, height: 10)
        )
        cache.prewarm(for: request)
        check(started.wait(timeout: .now() + 5) == .success, "the prewarm's decode starts")
        for _ in 0..<4 {
            returned.enter()
            DispatchQueue.global().async {
                _ = cache.image(for: request)
                returned.leave()
            }
        }
        check(
            returned.wait(timeout: .now() + 0.3) == .timedOut,
            "every caller waits for the running decode instead of racing it"
        )
        release.signal()
        check(returned.wait(timeout: .now() + 10) == .success, "every caller returns once the decode is done")
        lock.lock()
        let count = decodes
        lock.unlock()
        check(count == 1, "a picture asked for by several callers during one decode is decoded once (\(count) decodes)")
    }

    mutating func wallpaperCacheKeepsAPictureOverTheBudget() {
        let marker = wallpaperCacheProbeImage(width: 64, height: 64)
        let pictureBytes = (marker?.bytesPerRow ?? 0) * (marker?.height ?? 0)
        check(pictureBytes > 0, "the probe image has a byte size (\(pictureBytes))")
        var decodes = 0
        let cache = WallpaperCache(
            decode: { _, _ in
                decodes += 1
                return marker
            },
            byteLimit: pictureBytes - 1
        )
        let request = WallpaperCache.Request(
            url: URL(fileURLWithPath: "/none/huge.png"),
            modifiedAt: nil,
            pixelSize: CGSize(width: 64, height: 64)
        )
        let first = cache.image(for: request)
        let second = cache.image(for: request)
        check(first === marker && second === marker, "a picture over the budget is still returned to both callers")
        check(decodes == 1, "a picture larger than the whole budget stays decoded (\(decodes) decodes)")
    }

    mutating func wallpaperCacheWaitsForTheDecodeStillRunning() {
        let lock = NSLock()
        var decodes = 0
        var waits = 0
        let started = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let release = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let returned = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let marker = wallpaperCacheProbeImage()
        let cache = WallpaperCache(
            decode: { _, _ in
                lock.lock()
                decodes += 1
                let held = decodes <= 2
                let index = decodes - 1
                lock.unlock()
                if held {
                    started[index].signal()
                    release[index].wait()
                }
                return marker
            },
            waitTimeout: {
                lock.lock()
                waits += 1
                let ranOut = waits == 1
                lock.unlock()
                if ranOut { return 0 }
                release[1].signal()
                return 5
            })
        func picture(_ side: CGFloat) -> WallpaperCache.Request {
            WallpaperCache.Request(
                url: URL(fileURLWithPath: "/none/slow.png"),
                modifiedAt: nil,
                pixelSize: CGSize(width: side, height: side)
            )
        }
        func ask(_ request: WallpaperCache.Request, then signal: DispatchSemaphore) {
            DispatchQueue.global().async {
                _ = cache.image(for: request)
                signal.signal()
            }
        }
        let small = picture(10)
        let large = picture(40)
        ask(small, then: returned[0])
        check(started[0].wait(timeout: .now() + 5) == .success, "the first decode starts")
        ask(large, then: returned[1])
        check(
            started[1].wait(timeout: .now() + 5) == .success,
            "fixture: a caller whose wait ran out decodes beside the running decode"
        )
        release[0].signal()
        check(returned[0].wait(timeout: .now() + 5) == .success, "fixture: the first decode lands")
        ask(large, then: returned[2])
        check(returned[2].wait(timeout: .now() + 5) == .success, "fixture: a later caller returns")
        release[1].signal()
        check(returned[1].wait(timeout: .now() + 5) == .success, "fixture: the second decode lands")
        lock.lock()
        let count = decodes
        lock.unlock()
        check(
            count == 2,
            "a caller that arrives once the first of two decodes landed waits for the second (\(count) decodes)"
        )
    }

    mutating func wallpaperCacheKeepsTheEntryThatCoversMore() {
        let lock = NSLock()
        var decodes = 0
        let firstStarted = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let landed = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let marker = wallpaperCacheProbeImage()
        let cache = WallpaperCache(
            decode: { _, _ in
                lock.lock()
                decodes += 1
                let first = decodes == 1
                lock.unlock()
                if first {
                    firstStarted.signal()
                    release.wait()
                }
                return marker
            },
            waitTimeout: { 0 })
        func picture(_ side: CGFloat) -> WallpaperCache.Request {
            WallpaperCache.Request(
                url: URL(fileURLWithPath: "/none/slow.png"),
                modifiedAt: nil,
                pixelSize: CGSize(width: side, height: side)
            )
        }
        func ask(_ request: WallpaperCache.Request, then signal: DispatchSemaphore) {
            DispatchQueue.global().async {
                _ = cache.image(for: request)
                signal.signal()
            }
        }
        let small = picture(10)
        let large = picture(40)
        ask(small, then: landed[0])
        check(firstStarted.wait(timeout: .now() + 5) == .success, "the first decode starts")
        ask(large, then: landed[1])
        check(landed[1].wait(timeout: .now() + 5) == .success, "fixture: the caller that ran out lands its own decode")
        release.signal()
        check(landed[0].wait(timeout: .now() + 5) == .success, "fixture: the first decode lands after it")
        check(cache.image(for: large) === marker, "fixture: a later caller gets the picture")
        lock.lock()
        let count = decodes
        lock.unlock()
        check(
            count == 2,
            "the first of two decodes to land does not replace an entry that covers more (\(count) decodes)"
        )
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
            calls.count == 4,
            "the picture the taller display decoded serves the wider one (calls \(calls.count))"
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

        let smallPath = directory + "/small.png"
        wallpaperCacheProbeWritePNG(path: smallPath, width: 64, height: 32)
        if let small = WallpaperCache.decode(url: URL(fileURLWithPath: smallPath), pixelSize: CGSize(width: 512, height: 256)) {
            check(
                small.width == 64 && small.height == 32,
                "a picture within the bound decodes at native size (no upscale)"
            )
        } else {
            check(false, "small decode produced an image")
        }
    }

    mutating func wallpaperCacheSmallPictureStaysNative() {
        let directory = wallpaperCacheProbeDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let panoramaPath = directory + "/panorama.png"
        wallpaperCacheProbeWritePNG(path: panoramaPath, width: 640, height: 140)
        if let panorama = WallpaperCache.decode(
            url: URL(fileURLWithPath: panoramaPath), pixelSize: CGSize(width: 2560, height: 1664)
        ) {
            check(
                panorama.width == 640 && panorama.height == 140,
                "a panorama smaller than its cover decodes at its own pixels (\(panorama.width)x\(panorama.height))"
            )
        } else {
            check(false, "the panorama decodes")
        }
        check(
            WallpaperCache.coverBound(
                sourceWidth: 640, sourceHeight: 140, screen: CGSize(width: 2560, height: 1664)
            ) == 640,
            "a picture smaller than its cover is asked for no more than its longest side"
        )
        let overPath = directory + "/over.png"
        wallpaperCacheProbeWritePNG(path: overPath, width: 5000, height: 140)
        if let over = WallpaperCache.decode(
            url: URL(fileURLWithPath: overPath), pixelSize: CGSize(width: 2560, height: 1664)
        ) {
            check(
                over.width == 5000 && over.height == 140,
                "a picture short in one axis only still decodes at its own pixels (\(over.width)x\(over.height))"
            )
        } else {
            check(false, "the one-axis-short picture decodes")
        }
    }

    mutating func wallpaperCacheOneEntryServesTwoScreens() {
        var decodes: [String] = []
        let marker = wallpaperCacheProbeImage()
        let cache = WallpaperCache { _, pixels in
            decodes.append("\(Int(pixels.width))x\(Int(pixels.height))")
            return marker
        }
        func request(_ width: Double, _ height: Double) -> WallpaperCache.Request {
            WallpaperCache.Request(
                url: URL(fileURLWithPath: "/none/shared.png"),
                modifiedAt: nil,
                pixelSize: CGSize(width: width, height: height)
            )
        }
        let tall = cache.image(for: request(2560, 1664))
        let wide = cache.image(for: request(2560, 1440))
        check(
            decodes == ["2560x1664"],
            "two screens of different sizes sharing a picture decode it once (\(decodes))"
        )
        check(
            tall === wide && tall === marker,
            "the wider screen draws the taller screen's one entry"
        )
        _ = cache.image(for: request(1920, 1080))
        check(decodes == ["2560x1664"], "a screen the entry covers decodes nothing")
        _ = cache.image(for: request(2560, 1665))
        check(
            decodes == ["2560x1664", "2560x1665"],
            "a screen taller than the entry grows the one entry (\(decodes))"
        )
    }

    mutating func wallpaperCacheLargePictureDecodesAtTheCover() {
        let directory = wallpaperCacheProbeDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let bigPath = directory + "/big.png"
        wallpaperCacheProbeWritePNG(path: bigPath, width: 4000, height: 2000)
        if let big = WallpaperCache.decode(
            url: URL(fileURLWithPath: bigPath), pixelSize: CGSize(width: 512, height: 256)
        ) {
            check(
                big.width == 512 && big.height == 256,
                "a 2:1 picture larger than its cover decodes at the screen's cover, not at native"
            )
        } else {
            check(false, "the big decode produced an image")
        }
        let widePath = directory + "/wide.png"
        wallpaperCacheProbeWritePNG(path: widePath, width: 4000, height: 1000)
        if let wide = WallpaperCache.decode(
            url: URL(fileURLWithPath: widePath), pixelSize: CGSize(width: 512, height: 256)
        ) {
            check(
                wide.width == 1024 && wide.height == 256,
                "a 4:1 picture larger than its cover decodes at the cover its aspect asks for"
            )
        } else {
            check(false, "the wide decode produced an image")
        }
        check(
            WallpaperCache.coverBound(
                sourceWidth: 4000, sourceHeight: 1000, screen: CGSize(width: 512, height: 256)
            ) == 1024,
            "the cover of a picture with the detail stays below its native size"
        )
        if let normalized = WallpaperCache.decode(
            url: URL(fileURLWithPath: bigPath), pixelSize: CGSize(width: 512, height: 256)
        ) {
            let raw = normalized.bitmapInfo.rawValue
            check(
                normalized.bitsPerComponent == 8 && normalized.bitsPerPixel == 32
                    && raw & CGBitmapInfo.alphaInfoMask.rawValue == CGImageAlphaInfo.premultipliedFirst.rawValue
                    && raw & CGBitmapInfo.byteOrderMask.rawValue == CGBitmapInfo.byteOrder32Little.rawValue
                    && normalized.colorSpace == CGColorSpace(name: CGColorSpace.sRGB),
                "decoded wallpaper is normalized to sRGB premultiplied BGRA to avoid CG color-conversion copies"
            )
        }
        var evictDecodes = 0
        let evictable = WallpaperCache { _, _ in
            evictDecodes += 1
            return wallpaperCacheProbeImage(width: 16, height: 16)
        }
        let req = WallpaperCache.Request(
            url: URL(fileURLWithPath: bigPath), modifiedAt: nil, pixelSize: CGSize(width: 16, height: 16)
        )
        _ = evictable.image(for: req)
        check(evictable.cachedByteCount > 0, "cached wallpaper tracks its byte footprint")
        evictable.evictAll()
        check(evictable.cachedByteCount == 0 && evictable.cachedImage(for: req) == nil,
              "evictAll releases decoded wallpapers")
        _ = evictable.image(for: req)
        check(evictDecodes == 2, "a request after evictAll decodes again")
    }
}

private func wallpaperCacheProbeDirectory() -> String {
    let path = NSTemporaryDirectory() + "/wallpaper-cache-probe-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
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
