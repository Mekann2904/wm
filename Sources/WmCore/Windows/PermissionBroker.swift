import AppKit
import Darwin
import Foundation

public enum PermissionBroker {
    public enum Permission: String, Codable, CaseIterable {
        case accessibility
        case screenRecording

        var paneURL: URL? {
            let pane: String
            switch self {
            case .accessibility: pane = "Privacy_Accessibility"
            case .screenRecording: pane = "Privacy_ScreenCapture"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        }

        var paneTitle: String {
            switch self {
            case .accessibility: "Accessibility"
            case .screenRecording: "Screen Recording"
            }
        }
    }

    struct Host: Equatable {
        let path: String
        let bundleIdentifier: String?

        var name: String {
            (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        }
    }

    static let current: Host? = detect()

    static func detect() -> Host? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return host(containingExecutable: String(cString: buffer))
    }

    static func host(containingExecutable executable: String) -> Host? {
        guard let marker = executable.range(of: ".app/Contents/MacOS/") else { return nil }
        let path = String(executable[..<marker.lowerBound]) + ".app"
        return Host(path: path, bundleIdentifier: Bundle(path: path)?.bundleIdentifier)
    }

    static func granted(_ permission: Permission) -> Bool {
        switch permission {
        case .accessibility: AXKernel.isTrusted()
        case .screenRecording: CaptureManager.authorized
        }
    }

    static func missing() -> [String] {
        Permission.allCases.filter { !granted($0) }.map(line)
    }

    public static func line(for permission: Permission) -> String {
        let pane = "System Settings > Privacy & Security > \(permission.paneTitle)"
        guard let host = current else {
            return "\(permission.rawValue) is missing: this daemon runs without a broker app, so allow it"
                + " under \(pane) for whatever launched the daemon"
        }
        return "\(permission.rawValue) is missing for \(host.name): turn it on under \(pane),"
            + " or add \(host.path) with +"
    }

    private static var presented: Set<Permission> = []

    public static func presentGrantFlow(for permission: Permission) {
        guard presented.insert(permission).inserted else { return }
        if let url = permission.paneURL {
            NSWorkspace.shared.open(url)
        }
        if let host = current {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: host.path)])
        }
    }
}
