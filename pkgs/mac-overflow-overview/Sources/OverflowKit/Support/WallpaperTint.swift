import AppKit
import Foundation
import ImageIO

enum WallpaperTint {
    static let sampleMaxPixel = 24

    static func isSolidBlack(rgba: [UInt8], threshold: Int) -> Bool {
        guard rgba.count % 4 == 0, !rgba.isEmpty else { return false }
        guard threshold >= 0, threshold <= 255 else { return false }
        let alphaFloor = 255 - threshold
        for index in stride(from: 0, to: rgba.count, by: 4) {
            if Int(rgba[index + 3]) < alphaFloor { return false }
            if rgba[index] > threshold || rgba[index + 1] > threshold || rgba[index + 2] > threshold {
                return false
            }
        }
        return true
    }

    static func rgbaSample(url: URL, maxPixel: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let byteCount = width * height * 4
        let data = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        defer { data.deallocate() }
        guard
            let context = CGContext(
                data: data,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return [UInt8](UnsafeRawBufferPointer(start: data, count: byteCount))
    }

    static func isSolidBlack(url: URL, threshold: Int) -> Bool {
        guard let sample = rgbaSample(url: url, maxPixel: sampleMaxPixel) else { return false }
        return isSolidBlack(rgba: sample, threshold: threshold)
    }

    static func kittySolidArguments(socket: String, background: String, foreground: String) -> [String] {
        [
            "@", "--to", "unix:\(socket)",
            "set-colors", "--all", "--configured",
            "background=\(background)",
            "active_tab_background=\(background)",
            "inactive_tab_background=\(background)",
            "active_tab_foreground=\(foreground)",
        ]
    }

    static func kittyNormalArguments(
        socket: String,
        background: String,
        activeTabBackground: String,
        activeTabForeground: String,
        inactiveTabBackground: String
    ) -> [String] {
        [
            "@", "--to", "unix:\(socket)",
            "set-colors", "--all", "--configured",
            "background=\(background)",
            "active_tab_background=\(activeTabBackground)",
            "active_tab_foreground=\(activeTabForeground)",
            "inactive_tab_background=\(inactiveTabBackground)",
        ]
    }

    static let reassertIntervalTicks = 30

    static func shouldReassert(tickCount: Int) -> Bool {
        tickCount > 0 && tickCount % reassertIntervalTicks == 0
    }
}

public final class WallpaperTintController {
    private let kittyCommand: String
    private let solidBackground: String
    private let solidForeground: String
    private let normalBackground: String
    private let normalActiveTabBackground: String
    private let normalActiveTabForeground: String
    private let normalInactiveTabBackground: String
    private let threshold: Int
    private let sampleQueue = DispatchQueue(
        label: "mac-overflow-overview.wallpaper-tint",
        qos: .utility
    )
    private var generation = 0
    private var cachedPath: String?
    private var cachedModifiedAt: Date?

    private(set) var solidBlack = false

    var onChange: ((Bool) -> Void)?

    public init(config: Config) {
        kittyCommand = config.kitty.command
        solidBackground = config.kitty.solidBackground
        solidForeground = config.kitty.solidForeground
        normalBackground = config.kitty.normalBackground
        normalActiveTabBackground = config.kitty.normalActiveTabBackground
        normalActiveTabForeground = config.kitty.normalActiveTabForeground
        normalInactiveTabBackground = config.kitty.normalInactiveTabBackground
        threshold = config.wallpaper.solidBlackThreshold
    }

    public func evaluate(url: URL?) {
        generation += 1
        let generation = self.generation
        guard let url else {
            apply(sampled: false)
            return
        }
        let threshold = self.threshold
        sampleQueue.async { [weak self] in
            let sampled = WallpaperTint.isSolidBlack(url: url, threshold: threshold)
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.apply(sampled: sampled)
            }
        }
    }

    public func evaluateDesktopIfChanged() {
        let url = NSScreen.screens.first.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        guard let url else {
            if cachedPath != nil {
                cachedPath = nil
                cachedModifiedAt = nil
                apply(sampled: false)
            }
            return
        }
        let path = url.resolvingSymlinksInPath().path
        let modifiedAt = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if path == cachedPath, modifiedAt == cachedModifiedAt { return }
        cachedPath = path
        cachedModifiedAt = modifiedAt
        evaluate(url: url)
    }

    func reassert() {
        pushKittyColors()
    }

    public func reassertAfterKittyLaunch() {
        guard solidBlack else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.solidBlack else { return }
            self.pushKittyColors()
        }
    }

    private func apply(sampled: Bool) {
        guard sampled != solidBlack else { return }
        solidBlack = sampled
        tintLog("solid-black \(sampled ? "on" : "off")")
        pushKittyColors()
        onChange?(sampled)
    }

    func pushKittyColors() {
        guard !kittyCommand.isEmpty else { return }
        for socket in recentKittySockets() {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: kittyCommand)
            process.arguments = solidBlack
                ? WallpaperTint.kittySolidArguments(
                    socket: socket,
                    background: solidBackground,
                    foreground: solidForeground
                )
                : WallpaperTint.kittyNormalArguments(
                    socket: socket,
                    background: normalBackground,
                    activeTabBackground: normalActiveTabBackground,
                    activeTabForeground: normalActiveTabForeground,
                    inactiveTabBackground: normalInactiveTabBackground
                )
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                tintLog("kitty push failed \(error.localizedDescription)")
            }
        }
    }

    private func tintLog(_ message: String) {
        FileHandle.standardError.write(
            Data("[mac-overflow-overview] tint: \(message)\n".utf8)
        )
    }
}
