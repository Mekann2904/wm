import AppKit
import CoreGraphics
import Foundation
import WmCore

/// The machine's answers to `PlatformPort`: what `AXKernel`, `SpaceSight` and AppKit read, in one place.
package final class DarwinPlatform: PlatformPort {
    package init() {}

    package var sessionIsBlind: Bool {
        SessionSight.isUnavailable(sessionDictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    package var nativeSpaceSession: String? {
        NativeSpaceSession.current
    }

    package func accessibilityTrusted(prompt: Bool) -> Bool {
        AXKernel.isTrusted(prompt: prompt)
    }

    package func monitors() -> [MonitorInfo] {
        MonitorInfo.all()
    }

    package func spaceSnapshot(for monitors: [MonitorInfo]) -> SpaceSight.Snapshot? {
        SpaceSight.snapshot(monitors)
    }

    package var activeSpaceID: Int? {
        SpaceSight.activeSpaceID()
    }

    package var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    package var pointerLocation: Point? {
        let location = NSEvent.mouseLocation
        guard let primary = NSScreen.screens.first else { return nil }
        let maxY = primary.frame.origin.y + primary.frame.height
        return Point(x: Double(location.x), y: Double(maxY - location.y))
    }

    package var mouseButtonDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
    }

    package func isSystemPicker(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
    }

    package func windowList() -> [CGWindowSnapshot]? {
        AXKernel.windowList()
    }

    package func onScreenWindowList() -> [CGWindowSnapshot]? {
        AXKernel.windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    }

    package func onScreenSurfacesFrontToBack() -> [ScreenSurface] {
        guard let snapshots = AXKernel.windowList([.optionOnScreenOnly], kCGNullWindowID) else { return [] }
        return snapshots.compactMap { snapshot in
            guard let frame = snapshot.bounds, snapshot.pid >= 0 else { return nil }
            return ScreenSurface(id: snapshot.id, pid: Int(snapshot.pid), layer: snapshot.layer, frame: frame)
        }
    }

    package func windowServerInfo(_ id: WindowId) -> CGWindowSnapshot? {
        guard let info = AXKernel.windowServerInfo(id) else { return nil }
        return CGWindowSnapshot(
            id: id, pid: info.ownerPID, layer: info.layer, ownerName: info.ownerName,
            bounds: info.bounds, onScreen: true)
    }

    package func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        AXKernel.windowServerFrames(ids)
    }

    package func windowCornerRadius(_ id: WindowId) -> Double? {
        AXKernel.windowCornerRadius(id)
    }
}
