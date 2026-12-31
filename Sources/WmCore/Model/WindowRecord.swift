import AppKit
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

package enum WindowSizing: Equatable {
    case standard
    case fixed
    case minimum(CGSize)
}

public final class WindowRecord {
    public let windowID: WindowId
    public let pid: pid_t
    public internal(set) var ownerName: String
    public package(set) var title: String
    public let classification: WindowClass
    package let sizing: WindowSizing
    package var isFixedSize: Bool { sizing == .fixed }
    package var minimumSize: CGSize? {
        switch sizing {
        case .standard: return nil
        case .fixed: return CGSize(width: frame.width, height: frame.height)
        case .minimum(let size): return size
        }
    }
    package struct PublishFlags {
        package var offScreen: Bool = false
        package var isNativeFullscreen: Bool = false
        package var spaceID: Int? = nil
    }

    public package(set) var tilingMode: TilingMode = .tiled
    public package(set) var frame: Box
    public package(set) var frameObservedAt: CFAbsoluteTime
    package var publishFlags = PublishFlags()
    public package(set) var offScreen: Bool {
        @inline(__always) get { publishFlags.offScreen }
        @inline(__always) set { publishFlags.offScreen = newValue }
    }
    public package(set) var isNativeFullscreen: Bool {
        @inline(__always) get { publishFlags.isNativeFullscreen }
        @inline(__always) set { publishFlags.isNativeFullscreen = newValue }
    }
    public package(set) var spaceID: Int? {
        @inline(__always) get { publishFlags.spaceID }
        @inline(__always) set { publishFlags.spaceID = newValue }
    }
    public package(set) var writeFailures: Int = 0
    public let createdAt: CFAbsoluteTime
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

    package init(
        windowID: WindowId,
        pid: pid_t,
        ownerName: String,
        title: String,
        classification: WindowClass,
        frame: Box,
        isNativeFullscreen: Bool = false,
        createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
        sizing: WindowSizing = .standard,
        bundleIdentifier: String? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.ownerName = ownerName
        self.title = title
        self.classification = classification
        self.sizing = sizing
        self.frame = frame
        // The frame is the one read before this init, at the time the caller names.
        self.frameObservedAt = createdAt
        self.publishFlags = PublishFlags(
            offScreen: false,
            isNativeFullscreen: isNativeFullscreen,
            spaceID: nil
        )
        self.createdAt = createdAt
        if let bundleIdentifier {
            self.cachedBundleIdentifier = bundleIdentifier
        }
    }
}
