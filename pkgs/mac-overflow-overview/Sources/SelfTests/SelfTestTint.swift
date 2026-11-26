@testable import OverflowKit
import AppKit
import CoreGraphics
import Foundation
import ImageIO

extension SelfTest {
    mutating func wallpaperTintRules() {
        check(
            WallpaperTint.isSolidBlack(
                rgba: [0, 0, 0, 255, 4, 4, 4, 253],
                threshold: 8
            ),
            "near-opaque near-black pixels are solid black"
        )
        check(
            !WallpaperTint.isSolidBlack(
                rgba: [0, 0, 0, 255, 9, 0, 0, 255],
                threshold: 8
            ),
            "a channel above the threshold breaks the verdict"
        )
        check(
            !WallpaperTint.isSolidBlack(
                rgba: [0, 0, 0, 0],
                threshold: 8
            ),
            "transparent pixels are not solid black (alpha floor)"
        )
        check(
            !WallpaperTint.isSolidBlack(rgba: [], threshold: 8),
            "an empty sample is not solid black"
        )
        check(
            !WallpaperTint.isSolidBlack(rgba: [0, 0, 0, 255, 0], threshold: 8),
            "a sample with a partial pixel is not solid black"
        )
        check(
            !WallpaperTint.isSolidBlack(rgba: [0, 0, 0, 255], threshold: -1),
            "an out-of-range threshold never passes"
        )
        check(
            WallpaperTint.isSolidBlack(rgba: [255, 255, 255, 255], threshold: 255),
            "threshold 255 accepts anything opaque (documented degenerate)"
        )

        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("wallpaper-tint-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let black = directory.appendingPathComponent("black.png")
        let subject = directory.appendingPathComponent("subject.png")
        check(
            SelfTest.writePNG(
                url: black,
                pixels: [UInt8](repeating: 0, count: 16 * 9 * 4).enumerated().map { index, _ in
                    index % 4 == 3 ? 255 : 0
                },
                width: 16,
                height: 9
            ),
            "solid black fixture writes"
        )
        var subjectPixels = [UInt8](repeating: 0, count: 16 * 9 * 4)
        for offset in stride(from: 0, to: subjectPixels.count, by: 4) {
            subjectPixels[offset + 3] = 255
        }
        let center = (9 / 2 * 16 + 16 / 2) * 4
        subjectPixels[center] = 200
        subjectPixels[center + 1] = 180
        subjectPixels[center + 2] = 160
        check(
            SelfTest.writePNG(url: subject, pixels: subjectPixels, width: 16, height: 9),
            "subject fixture writes"
        )
        check(
            WallpaperTint.isSolidBlack(url: black, threshold: 8),
            "a solid black image file is solid black"
        )
        check(
            !WallpaperTint.isSolidBlack(url: subject, threshold: 8),
            "an image with a bright subject is not solid black"
        )
        check(
            !WallpaperTint.isSolidBlack(
                url: directory.appendingPathComponent("missing.png"),
                threshold: 8
            ),
            "an unreadable file is not solid black (safe default)"

        )

        check(
            WallpaperTint.kittySolidArguments(socket: "/tmp/mykitty-42", background: "#000000", foreground: "#c0caf5")
                == [
                    "@", "--to", "unix:/tmp/mykitty-42",
                    "set-colors", "--all", "--configured",
                    "background=#000000",
                    "active_tab_background=#000000",
                    "inactive_tab_background=#000000",
                    "active_tab_foreground=#c0caf5",
                ],
            "solid push blanks every runtime-colorable kitty surface and keeps tabs readable"
        )

        check(
            WallpaperTint.kittyNormalArguments(
                socket: "/tmp/mykitty-42",
                background: "#141414",
                activeTabBackground: "#7aa2f7",
                activeTabForeground: "#16161e",
                inactiveTabBackground: "#292e42"
            )
                == [
                    "@", "--to", "unix:/tmp/mykitty-42",
                    "set-colors", "--all", "--configured",
                    "background=#141414",
                    "active_tab_background=#7aa2f7",
                    "active_tab_foreground=#16161e",
                    "inactive_tab_background=#292e42",
                ],
            "leaving the mode explicitly restores configured colors for future windows"
        )

        check(
            !WallpaperTint.shouldReassert(tickCount: 0)
                && !WallpaperTint.shouldReassert(tickCount: 1)
                && !WallpaperTint.shouldReassert(tickCount: 29)
                && WallpaperTint.shouldReassert(tickCount: 30)
                && !WallpaperTint.shouldReassert(tickCount: 31)
                && WallpaperTint.shouldReassert(tickCount: 60),
            "periodic re-assert fires on interval boundaries only"
        )

        check(
            near(
                BarStyle.backgroundAlpha(solidBlackWallpaper: false),
                0.0
            ),
            "normal wallpaper keeps the strip fully transparent"
        )
        check(
            near(BarStyle.backgroundAlpha(solidBlackWallpaper: true), 1.0),
            "solid-black mode paints the strip fully opaque"
        )

        let config = try? Config.parse(
            """
            [wallpaper]
            directory = "/nix/store/wallpapers"
            solid-black-threshold = 4

            [kitty]
            command = "/opt/homebrew/bin/kitty"
            solid-background = "#000000"
            solid-foreground = "#c0caf5"
            normal-background = "#141414"
            normal-active-tab-background = "#7aa2f7"
            normal-active-tab-foreground = "#16161e"
            normal-inactive-tab-background = "#292e42"
            """
        )
        check(
            config?.wallpaper.solidBlackThreshold == 4
                && config?.kitty.command == "/opt/homebrew/bin/kitty"
                && config?.kitty.solidBackground == "#000000"
                && config?.kitty.solidForeground == "#c0caf5"
                && config?.kitty.normalBackground == "#141414"
                && config?.kitty.normalActiveTabBackground == "#7aa2f7"
                && config?.kitty.normalActiveTabForeground == "#16161e"
                && config?.kitty.normalInactiveTabBackground == "#292e42",
            "config parses the solid-black threshold and kitty colors"
        )
        do {
            _ = try Config.parse("solid-black-threshold = 4")
            check(false, "solid-black-threshold outside [wallpaper] is rejected")
        } catch {
            check(true, "solid-black-threshold outside [wallpaper] is rejected")
        }
        do {
            _ = try Config.parse("[kitty]\nunknown-key = \"x\"")
            check(false, "unknown [kitty] keys are rejected")
        } catch {
            check(true, "unknown [kitty] keys are rejected")
        }
        do {
            _ = try Config.parse("[wallpaper]\nsolid-black-threshold = 256")
            check(false, "solid-black-threshold out of range is rejected")
        } catch {
            check(true, "solid-black-threshold out of range is rejected")
        }
        do {
            _ = try Config.parse("[kitty]\ncommand = \"/bin/kitty\"\nsolid-background = \"000000zz\"")
            check(false, "kitty colors must be hex when a command is set")
        } catch {
            check(true, "kitty colors must be hex when a command is set")
        }
        check(
            (try? Config.parse("[kitty]\nsolid-background = \"#000000\"")) != nil,
            "kitty colors are not validated when no command is set"
        )
    }

    private static func writePNG(url: URL, pixels: [UInt8], width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return false }
        let data = UnsafeMutableRawPointer.allocate(byteCount: pixels.count, alignment: 64)
        defer { data.deallocate() }
        pixels.withUnsafeBytes { source in
            data.copyMemory(from: source.baseAddress!, byteCount: pixels.count)
        }
        guard
            let context = CGContext(
                data: data,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let image = context.makeImage()
        else { return false }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
