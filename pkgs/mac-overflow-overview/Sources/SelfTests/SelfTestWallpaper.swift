@testable import OverflowKit
import CoreGraphics
import Foundation
import ImageIO

extension SelfTest {
    mutating func wallpaperPanelRules() {
        let workArea = Box(x: 100, y: 20, width: 1000, height: 800)
        let full = WallpaperPanelController.panelFrame(
            workArea: workArea,
            outerGap: 8,
            width: 260,
            height: 100_000
        )
        check(
            near(full.x, 108) && near(full.y, 28) && near(full.width, 260) && near(full.height, 784),
            "picker frame anchors at the work area's left edge and fills the inset height"
        )
        let short = WallpaperPanelController.panelFrame(
            workArea: workArea,
            outerGap: 8,
            width: 260,
            height: 300
        )
        check(
            near(short.y, 28) && near(short.height, 300),
            "short content keeps the top-anchored position (list grows downward)"
        )
        let degenerate = WallpaperPanelController.panelFrame(
            workArea: workArea,
            outerGap: 0,
            width: 260,
            height: 300
        )
        check(
            near(degenerate.x, 100) && near(degenerate.y, 20) && near(degenerate.height, 300),
            "gapless configs anchor at the work area's raw left edge"
        )

        check(
            WallpaperPanelController.imageFileNames(
                from: ["b.png", "a.jpg", "c.txt", ".hidden.png", "d.PNG", "e.jpeg", ""]
            ) == ["a.jpg", "b.png", "d.PNG", "e.jpeg"],
            "listing keeps image files only and sorts naturally (dotfiles and non-images skipped)"
        )
        check(
            WallpaperPanelController.imageFileNames(
                from: ["00-pond_shed.png", "01-wallpaper.jpg", "2-late.png"]
            ) == ["00-pond_shed.png", "01-wallpaper.jpg", "2-late.png"],
            "generator's zero-padded prefixes keep the configured order"
        )

        check(
            near(
                WallpaperPanelView.clampedScrollOffset(
                    offset: -10, contentHeight: 300, viewHeight: 400
                ),
                0
            ),
            "a fitting list pins at the top regardless of wheel input"
        )
        check(
            near(
                WallpaperPanelView.clampedScrollOffset(
                    offset: -10, contentHeight: 1000, viewHeight: 400
                ),
                0
            ),
            "negative scroll offsets clamp to the top"
        )
        check(
            near(
                WallpaperPanelView.clampedScrollOffset(
                    offset: 700, contentHeight: 1000, viewHeight: 400
                ),
                600
            ),
            "scroll offsets clamp to content minus view height"
        )

        let width: CGFloat = 300
        let rowHeight = WallpaperPanelView.rowHeight
        check(
            WallpaperPanelView.rowIndex(
                at: CGPoint(x: 0, y: WallpaperPanelView.padding + 1),
                viewWidth: width,
                offset: 0,
                entryCount: 3
            ) == 0
                && WallpaperPanelView.rowIndex(
                    at: CGPoint(
                        x: 299,
                        y: WallpaperPanelView.padding + WallpaperPanelView.thumbnailHeight - 5
                    ),
                    viewWidth: width,
                    offset: 0,
                    entryCount: 3
                ) == 0,
            "the whole first card (full width) is one hit target"
        )
        check(
            WallpaperPanelView.rowIndex(
                at: CGPoint(x: 130, y: WallpaperPanelView.padding - 1),
                viewWidth: width,
                offset: 0,
                entryCount: 3
            ) == nil,
            "the top padding band is not a hit target"
        )
        check(
            WallpaperPanelView.rowIndex(
                at: CGPoint(x: 130, y: -10),
                viewWidth: width,
                offset: rowHeight,
                entryCount: 3
            ) == 0,
            "the hit test accounts for the scroll offset"
        )

        check(
            WallpaperPanelController.sameWallpaper("/a/b.jpg", "/a/b.jpg"),
            "identical paths match"
        )
        check(
            !WallpaperPanelController.sameWallpaper("/a/b.jpg", "/a/c.jpg"),
            "same-named files in different directories do not match"
        )
        check(
            !WallpaperPanelController.sameWallpaper("/a/b.jpg", nil)
                && !WallpaperPanelController.sameWallpaper("", "/a/b.jpg"),
            "empty sides never match"
        )
        let temporary = NSTemporaryDirectory() + "/wallpaper-selftest-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(
            atPath: temporary,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        let target = temporary + "/target.png"
        try? "x".write(toFile: target, atomically: true, encoding: .utf8)
        let link = temporary + "/00-target.png"
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        check(
            WallpaperPanelController.sameWallpaper(link, target),
            "symlinked listings resolve to the desktop picture's path"
        )

        let script = WallpaperPanelController.applyScriptArguments(
            path: "/nix/store/x/pond_shed.png"
        )
        check(
            script.last == "/nix/store/x/pond_shed.png",
            "the apply script passes the file as its only argument"
        )
        check(
            script.filter { $0 == "-e" }.count == 6,
            "the apply script keeps the helper's six AppleScript lines"
        )
        check(
            script.contains { $0.contains("System Events") }
                && script.contains { $0.contains("desktops") },
            "the apply script drives System Events over every desktop"
        )
    }

    mutating func wallpaperEmptyListingRules() {
        let workArea = Box(x: 100, y: 20, width: 1000, height: 800)
        let empty = WallpaperPanelView.contentHeight(entryCount: 0)
        let frame = WallpaperPanelController.panelFrame(
            workArea: workArea,
            outerGap: 8,
            width: WallpaperPanelController.panelWidth,
            height: Double(empty)
        )
        check(
            near(frame.x, 108) && near(frame.y, 28)
                && near(frame.width, WallpaperPanelController.panelWidth),
            "an empty listing keeps the fixed-width drawer at the work area's left edge, top-anchored"
        )
        check(
            frame.height - Double(WallpaperPanelView.padding * 2) >= 11,
            "an empty listing stores a drawer with an 11 pt label line inside the padding "
                + "(height \(frame.height) pt)"
        )
    }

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
