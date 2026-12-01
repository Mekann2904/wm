import AppKit
import WmCore

protocol EdgeCovering: AnyObject {
    /// Shows an opaque wallpaper panel over `frame` (global, top-left origin) on
    /// the display with `screen`, replacing any panel shown there before: above
    /// everything except `key`, the glide's key window, and what was raised
    /// above that.
    func show(_ frame: Box, on screen: MonitorId, below key: WindowId?, image: CGImage?)
    func hide()
}

extension EdgeCovering {
    /// Creates the panels of `screens` ahead of the first glide that needs them.
    func prewarm(_ screens: [MonitorInfo], image: (MonitorId) -> CGImage?) {}
}

/// The panels a glide through a shared edge hides behind: the wallpaper where
/// nothing covers them, in front of the active app's other windows and behind
/// the key window, so the raised neighbour windows stay visible over them.
/// Each display keeps one window: a window's first show uploads its wallpaper
/// and stalls the main thread for a tenth of a second, every later one is free.
final class EdgeCovers: EdgeCovering {
    private final class Panel {
        let window: NSWindow
        let backdrop = CALayer()

        init(image: CGImage?) {
            window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.level = .normal
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.isExcludedFromWindowsMenu = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = NSView(frame: .zero)
            view.wantsLayer = true
            let root = CALayer()
            root.masksToBounds = true
            root.backgroundColor = NSColor.black.cgColor
            view.layer = root
            window.contentView = view
            backdrop.contentsGravity = .resizeAspectFill
            backdrop.masksToBounds = true
            backdrop.contents = image
            root.addSublayer(backdrop)
        }

        func show(_ rect: CGRect, display: CGRect, below key: WindowId?) {
            window.setContentSize(rect.size)
            window.setFrameOrigin(rect.origin)
            backdrop.frame = CGRect(
                x: display.minX - rect.minX, y: display.minY - rect.minY, width: display.width, height: display.height)
            if let key {
                window.order(.below, relativeTo: Int(key))
            } else {
                window.orderFront(nil)
            }
        }
    }

    private var panels: [MonitorId: Panel] = [:]

    /// AppKit's bottom-left origin, from a top-left global frame.
    static func appKitRect(_ box: Box) -> CGRect {
        let top = NSScreen.screens.map(\.frame.maxY).max() ?? 0
        return CGRect(x: box.x, y: top - box.y - box.height, width: box.width, height: box.height)
    }

    /// The display whose frame holds `box` horizontally and meets it vertically.
    static func display(containing box: Box) -> MonitorId? {
        let rect = appKitRect(box)
        return NSScreen.screens.first {
            $0.frame.minX <= rect.minX && rect.maxX <= $0.frame.maxX
                && $0.frame.minY < rect.maxY && rect.minY < $0.frame.maxY
        }.flatMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
    }

    func prewarm(_ screens: [MonitorInfo], image: (MonitorId) -> CGImage?) {
        for screen in screens {
            let panel = Panel(image: image(screen.id))
            panels[screen.id] = panel
            // A transparent first show uploads the wallpaper; the window server
            // keeps the backing store once the window is ordered out.
            panel.window.alphaValue = 0
            panel.window.orderFront(nil)
            panel.window.orderOut(nil)
            panel.window.alphaValue = 1
        }
    }

    func show(_ frame: Box, on screen: MonitorId, below key: WindowId?, image: CGImage?) {
        let rect = Self.appKitRect(frame)
        guard rect.width > 0, rect.height > 0 else { return }
        let display = Self.display(screen)?.frame ?? NSScreen.screens.first?.frame ?? rect
        let panel = panels[screen] ?? Panel(image: image)
        panels[screen] = panel
        panel.show(rect, display: display, below: key)
    }

    func hide() {
        for panel in panels.values {
            panel.window.orderOut(nil)
        }
    }

    static func display(_ id: MonitorId) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}
