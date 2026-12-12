import AppKit
import ApplicationServices
import Foundation

/// What the kernel knows of one window, read from the accessibility tree and the window
/// server: its identity, its class, its frame and what the kernel decided of it.
public enum TilingMode: String, Codable {
    case tiled
    case userFloating
    case writeFailureFloating
    /// Floating because its workspace's grid is off. It is a column again when the grid comes
    /// back, and when it reaches a workspace whose grid is on.
    case gridOffFloating
}

public enum WindowClass {
    case tiled
    case floatingTracked
    case unmanaged
}

public final class WindowRecord {
    public let windowID: WindowId
    public let pid: pid_t
    public let element: AXUIElement
    public let appElement: AXUIElement
    public internal(set) var ownerName: String
    public internal(set) var title: String
    public let classification: WindowClass
    public internal(set) var tilingMode: TilingMode = .tiled
    public internal(set) var frame: Box
    public internal(set) var frameObservedAt: CFAbsoluteTime
    public internal(set) var offScreen = false
    public internal(set) var isNativeFullscreen = false
    public internal(set) var spaceID: Int?
    public internal(set) var writeFailures: Int = 0
    public let createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var cachedBundleIdentifier: String?
    private var cachedServerCornerRadius: Double??

    public var isTiled: Bool {
        classification == .tiled && tilingMode == .tiled
    }

    public var isFloating: Bool {
        classification == .floatingTracked || (classification == .tiled && tilingMode != .tiled)
    }

    public func resolvedBundleIdentifier() -> String? {
        if let cached = cachedBundleIdentifier {
            return cached.isEmpty ? nil : cached
        }
        let value = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        cachedBundleIdentifier = value
        return value.isEmpty ? nil : value
    }

    /// The corner radius the window server draws for the window: `read` runs once, the first
    /// time the kernel asks.
    public func serverCornerRadius(read: () -> Double?) -> Double? {
        if let cached = cachedServerCornerRadius {
            return cached
        }
        let value = read()
        cachedServerCornerRadius = .some(value)
        return value
    }

    init(
        windowID: WindowId,
        pid: pid_t,
        element: AXUIElement,
        appElement: AXUIElement,
        ownerName: String,
        title: String,
        classification: WindowClass,
        frame: Box,
        isNativeFullscreen: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
        self.appElement = appElement
        self.ownerName = ownerName
        self.title = title
        self.classification = classification
        self.frame = frame
        self.frameObservedAt = CFAbsoluteTimeGetCurrent()
        self.isNativeFullscreen = isNativeFullscreen
    }
}
