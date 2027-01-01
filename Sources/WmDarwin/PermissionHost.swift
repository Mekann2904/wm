import AppKit
import Darwin
import Foundation
import WmCore

/// The app the user must trust for the daemon's permissions, and the answers the daemon gives
/// `PermissionBroker` on its machine: the host in its lines and in Finder beside the pane, the
/// AX trust check and the screen-recording request the daemon's permission answers make.
package enum PermissionHost {
    package struct Host: Equatable {
        package let path: String
        let bundleIdentifier: String?

        package var name: String {
            (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        }
    }

    static let current: Host? = detect()

    static func detect() -> Host? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return host(containingExecutable: String(cString: buffer))
    }

    package static func host(containingExecutable executable: String) -> Host? {
        guard let marker = executable.range(of: ".app/Contents/MacOS/") else { return nil }
        let path = String(executable[..<marker.lowerBound]) + ".app"
        return Host(path: path, bundleIdentifier: Bundle(path: path)?.bundleIdentifier)
    }

    static func granted(_ permission: PermissionBroker.Permission) -> Bool {
        switch permission {
        case .accessibility: AXKernel.isTrusted()
        case .screenRecording: DarwinPictures.authorized
        }
    }

    static func line(for permission: PermissionBroker.Permission) -> String {
        let pane = "System Settings > Privacy & Security > \(permission.paneTitle)"
        guard let host = current else {
            return PermissionBroker.unhostedLine(for: permission)
        }
        return "\(permission.rawValue) is missing for \(host.name): turn it on under \(pane),"
            + " or add \(host.path) with +"
    }

    static func reveal() {
        guard let host = current else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: host.path)])
    }

    /// Hands the broker the daemon's answers; the composition root calls it once, before a plugin starts.
    package static func install() {
        PermissionBroker.check = granted
        PermissionBroker.ask = { permission in
            permission == .screenRecording ? DarwinPictures.requestAuthorization() : granted(permission)
        }
        PermissionBroker.describe = line
        PermissionBroker.revealHostApp = reveal
    }
}
