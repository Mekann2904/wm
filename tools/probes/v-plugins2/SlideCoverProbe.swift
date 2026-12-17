import AppKit
import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import ScreenCaptureKit
@testable import Transitions
import WmCore
import WmSelfTests

/// The slide's cover on screen, mid-slide. A red panel stands in for a window of the workspace being left.
/// The slide moves its snapshot 1500 pt right under a cover whose wallpaper is green. A capture of the
/// display taken while the cover stands shows what is painted under the window's old frame once the
/// snapshot has left it: the window again when the cover's bottom layer is a capture of the display,
/// the wallpaper when it is the desktop image. The exit code is 1 when the window shows there again.
enum SlideCoverProbe {
    struct Spot {
        let name: String
        let x: Int
        let y: Int
    }

    static func run(_ arguments: [String]) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { exit(3) }
        Task { @MainActor in await exercise() }
        app.run()
        return 0
    }

    /// The pixel at a point of a captured display, counted from its top-left corner. Drawing the capture
    /// into a fresh context keeps its row order: the first row in memory is the top row.
    static func pixel(_ image: CGImage, at spot: Spot) -> String {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return "no-context" }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard image.width > spot.x, image.height > spot.y else { return "outside" }
        let index = (spot.y * image.width + spot.x) * 4
        return "\(data[index]),\(data[index + 1]),\(data[index + 2])"
    }

    static func write(_ image: CGImage, to path: String) {
        guard let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    static func onScreen(_ window: NSWindow) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], CGWindowID(window.windowNumber)) as? [NSDictionary]
        return !(list ?? []).isEmpty
    }

    @MainActor static func screenshot(display: UInt32, width: Int, height: Int) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
            let screen = content.displays.first(where: { $0.displayID == display })
        else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: screen, excludingWindows: []), configuration: configuration)
    }

    @MainActor static func exercise() async {
        let app = NSApplication.shared
        let hold = 4.0
        let out = argumentsOut()
        guard let screen = NSScreen.screens.first,
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else {
            print("slide-cover: no screen")
            exit(2)
        }
        let width = Double(screen.frame.width), height = Double(screen.frame.height)
        let display = number.uint32Value
        let monitor = MonitorInfo(
            id: display,
            workArea: Box(x: 0, y: 0, width: width, height: height),
            frame: Box(x: 0, y: 0, width: width, height: height))
        let red = NSPanel(
            contentRect: NSRect(x: 400, y: 300, width: 400, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        red.isOpaque = true
        red.backgroundColor = .red
        red.level = .floating
        red.ignoresMouseEvents = true
        red.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let redView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        redView.wantsLayer = true
        redView.layer?.backgroundColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        red.contentView = redView
        red.orderFrontRegardless()
        red.displayIfNeeded()
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard onScreen(red) else {
            print("slide-cover: the red panel is not on screen (window \(red.windowNumber))")
            exit(2)
        }

        let from = Box(x: 400, y: height - 600, width: 400, height: 300)
        let to = Box(x: 1900, y: height - 600, width: 400, height: 300)
        let under = Spot(name: "under-old-frame", x: Int(from.x + from.width / 2), y: Int(from.y + from.height / 2))
        let landed = Spot(name: "at-destination", x: Int(to.x + to.width / 2), y: Int(to.y + to.height / 2))
        let beside = Spot(name: "beside-old-frame", x: Int(from.x + from.width / 2), y: Int(from.y + from.height + 120))
        let spots = [under, landed, beside]
        guard let before = await screenshot(display: display, width: Int(width), height: Int(height)) else {
            print("slide-cover: no capture of the display; the screen recording grant is missing")
            exit(2)
        }
        write(before, to: out + "/cover-before.png")
        let redPixel = pixel(before, at: under)
        print("slide-cover before the slide: red-panel-on-screen=true"
            + spots.map { " \($0.name)=\(pixel(before, at: $0))" }.joined())

        let green = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        green.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        green.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let wallpaper = green.makeImage()!
        let slide = WorkspaceSlide(desktopImage: { _ in wallpaper })
        slide.animate(
            monitor: monitor, viewport: monitor.frame,
            entries: [TransitionEntry(id: WindowId(red.windowNumber), from: from, to: to)], duration: hold,
            applyRealFrames: {}, completion: {})
        func cover() -> NSPanel? {
            app.windows.compactMap { $0 as? NSPanel }.first {
                $0.level == .floating && $0.isOpaque && $0.ignoresMouseEvents && $0.frame == NSRect(
                    x: 0, y: 0, width: width, height: height)
            }
        }
        var panel: NSPanel?
        let deadline = Date().addingTimeInterval(5)
        while panel == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
            panel = cover()
        }
        guard let panel, let layers = panel.contentView?.layer?.sublayers, layers.count == 2 else {
            print("slide-cover: the cover never stood (window \(red.windowNumber))")
            exit(2)
        }
        try? await Task.sleep(nanoseconds: UInt64(hold * 0.6 * 1_000_000_000))
        let bottom = layers[0], moving = layers[1]
        let bottomImage = bottom.contents.map { unsafeDowncast($0 as AnyObject, to: CGImage.self) }
        let snapshotX = Int(moving.presentation()?.frame.minX ?? -1)
        let oldFrameEndsAt = Int(from.x + from.width)
        guard let during = await screenshot(display: display, width: Int(width), height: Int(height)) else {
            print("slide-cover: no capture of the display mid-slide")
            exit(2)
        }
        write(during, to: out + "/cover-mid.png")
        let midPixel = pixel(during, at: under)
        let ghost = snapshotX > oldFrameEndsAt && midPixel == redPixel
        print("slide-cover mid-slide: cover-standing=\(panel.isVisible) snapshot-x=\(snapshotX)"
            + " old-frame-ends-at-x=\(oldFrameEndsAt)"
            + " bottom-layer=\(bottomImage.map { "\($0.width)x\($0.height)" } ?? "nil")"
            + " bottom-layer-is-the-wallpaper=\(bottomImage === wallpaper)"
            + spots.map { " screenshot-\($0.name)=\(pixel(during, at: $0))" }.joined())
        print("slide-cover verdict: the left window shows again under its old frame=\(ghost)")
        fflush(stdout)
        exit(ghost ? 1 : 0)
    }

    static func argumentsOut() -> String {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--out"), arguments.count > index + 1 {
            return arguments[index + 1]
        }
        return NSTemporaryDirectory()
    }
}
