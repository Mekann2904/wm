import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The permissions a plugin that reads the screen or the AX tree asks the user for. The daemon
/// installs its answers once, before the first plugin starts (the host app in the lines and in
/// Finder beside the pane, the AX trust check, the screen-recording preflight it caches), and the
/// kit answers from a script; a plugin's own suite, which has neither, gets the system's own
/// answer and a line that names no host app.
public enum PermissionBroker {
    public enum Permission: String, Codable, CaseIterable {
        case accessibility
        case screenRecording

        package var paneURL: URL? {
            let pane: String
            switch self {
            case .accessibility: pane = "Privacy_Accessibility"
            case .screenRecording: pane = "Privacy_ScreenCapture"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        }

        package var paneTitle: String {
            switch self {
            case .accessibility: "Accessibility"
            case .screenRecording: "Screen Recording"
            }
        }
    }

    package static var check: (Permission) -> Bool = { permission in
        switch permission {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    package static var ask: (Permission) -> Bool = { permission in
        switch permission {
        case .accessibility:
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        case .screenRecording:
            CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        }
    }

    package static var describe: (Permission) -> String = unhostedLine

    package static func unhostedLine(for permission: Permission) -> String {
        let pane = "System Settings > Privacy & Security > \(permission.paneTitle)"
        return "\(permission.rawValue) is missing: this daemon runs without a broker app, so allow it"
            + " under \(pane) for whatever launched the daemon"
    }

    package static var revealHostApp: () -> Void = {}

    private static var presented: Set<Permission> = []

    /// Asks the system for the permission; true when the screen or the AX tree may be read after.
    public static func request(_ permission: Permission) -> Bool {
        ask(permission)
    }

    /// One line for the log: what is missing and where it is turned on.
    public static func line(for permission: Permission) -> String {
        describe(permission)
    }

    /// Opens the privacy pane of the permission, once per permission.
    public static func presentGrantFlow(for permission: Permission) {
        guard presented.insert(permission).inserted else { return }
        if let url = permission.paneURL {
            NSWorkspace.shared.open(url)
        }
        revealHostApp()
    }
}
