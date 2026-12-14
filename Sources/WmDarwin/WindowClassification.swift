import AppKit
import ApplicationServices
import WmCore
import WmKernel

/// How a window is classed from what the accessibility tree and the window server say of it. This is
/// the machine's side: the platform's scan asks, and the observer's path for a created window.
package enum WindowClassification {
    package static func fastPathTiled(subrole: String, layer: Int) -> Bool {
        subrole == kAXStandardWindowSubrole && isLayoutSurface(layer: layer)
    }

    package static func isLayoutSurface(layer: Int) -> Bool {
        layer == 0
    }

    package static func creationReadiness(subrole: String, frame: Box?) -> Bool {
        guard !subrole.isEmpty else { return false }
        guard let frame, frame.width > 0, frame.height > 0 else { return false }
        return true
    }

    enum CreatedWindowOutcome {
        case draft(NewWindowDraft)
        case unmanaged
        case warmup
    }

    package static func isWineExecutableName(_ basename: String) -> Bool {
        basename.lowercased().hasPrefix("wine")
    }

    package static let systemPromptBundleIdentifiers: Set<String> = [
        "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.UserNotificationCenter",
        "com.apple.coreservices.uiagent",
    ]

    package static func isUnmanagedProcess(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return isSystemPrompt(app) || isWineExecutableName(app.executableURL?.lastPathComponent ?? "")
    }

    static func isSystemPrompt(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return isSystemPrompt(app)
    }

    private static func isSystemPrompt(_ app: NSRunningApplication) -> Bool {
        systemPromptBundleIdentifiers.contains(app.bundleIdentifier ?? "")
    }

    package static func isNonWindowRole(_ role: String) -> Bool {
        !role.isEmpty && role != kAXWindowRole as String
    }

    static func classifyCreated(_ element: AXUIElement) -> CreatedWindowOutcome {
        let role = AXKernel.stringValue(element, kAXRoleAttribute as String) ?? ""
        if isNonWindowRole(role) { return .unmanaged }
        guard let id = AXKernel.windowIDIfWindow(role: role, element) else { return .warmup }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, pid != getpid() else {
            return .warmup
        }
        if isUnmanagedProcess(pid: pid) {
            return .unmanaged
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXKernel.applyMessagingTimeout(appElement, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        AXKernel.applyMessagingTimeout(element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        let subrole = AXKernel.stringValue(element, kAXSubroleAttribute as String) ?? ""
        guard let info = AXKernel.windowServerInfo(id),
            creationReadiness(subrole: subrole, frame: info.bounds)
        else { return .warmup }
        let ownerName = info.ownerName.isEmpty ? "pid \(pid)" : info.ownerName
        if fastPathTiled(subrole: subrole, layer: info.layer) {
            return .draft(
                NewWindowDraft(
                    windowID: id,
                    pid: pid,
                    element: element,
                    appElement: appElement,
                    ownerName: ownerName,
                    title: nil,
                    classification: .tiled,
                    frame: info.bounds
                )
            )
        }
        let classification = classify(
            subrole: subrole,
            layer: info.layer,
            bounds: info.bounds,
            element: element
        )
        Trace.log(
            "classify id=\(id) pid=\(pid) owner=\(ownerName) subrole=\(subrole) layer=\(info.layer) -> \(classification)"
        )
        guard classification != .unmanaged else { return .unmanaged }
        let title = AXKernel.stringValue(element, kAXTitleAttribute as String)
        return .draft(
            NewWindowDraft(
                windowID: id,
                pid: pid,
                element: element,
                appElement: appElement,
                ownerName: ownerName,
                title: title,
                classification: classification,
                frame: info.bounds
            )
        )
    }

    private static let themeWidgetControlServiceBundleID =
        "com.apple.appkit.xpc.ThemeWidgetControlViewService"

    package static func isThemeWidgetControlMirror(
        subrole: String,
        bounds: Box?,
        childBundleIdentifiers: [String]
    ) -> Bool {
        guard subrole == kAXDialogSubrole, let bounds else { return false }
        let creationGeometry = abs(bounds.width - 66) <= 2
            && abs(bounds.height - 20) <= 2
        let settledServiceChild = bounds.width > 0 && bounds.width <= 100
            && bounds.height > 0 && bounds.height <= 50
            && childBundleIdentifiers.contains(themeWidgetControlServiceBundleID)
        return creationGeometry || settledServiceChild
    }

    private static func childBundleIdentifiers(of element: AXUIElement) -> [String] {
        AXKernel.elementArrayValue(element, kAXChildrenAttribute as String).compactMap { child in
            var childPID: pid_t = 0
            guard AXUIElementGetPid(child, &childPID) == .success, childPID > 0 else {
                return nil
            }
            return NSRunningApplication(processIdentifier: childPID)?.bundleIdentifier
        }
    }

    static func classify(subrole: String, layer: Int, bounds: Box?, element: AXUIElement) -> WindowClass {
        guard isLayoutSurface(layer: layer) else { return .unmanaged }
        guard let bounds, bounds.width > 0, bounds.height > 0 else {
            return .unmanaged
        }
        switch subrole {
        case kAXStandardWindowSubrole:
            return .tiled
        case kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, "AXUtilityWindow":
            if isThemeWidgetControlMirror(
                subrole: subrole,
                bounds: bounds,
                childBundleIdentifiers: []
            ) {
                return .unmanaged
            }
            if subrole == kAXDialogSubrole, bounds.width <= 100, bounds.height <= 50,
                isThemeWidgetControlMirror(
                    subrole: subrole,
                    bounds: bounds,
                    childBundleIdentifiers: childBundleIdentifiers(of: element)
                )
            {
                return .unmanaged
            }
            return AXKernel.hasMainWindowControls(element) ? .tiled : .floatingTracked
        case kAXSheetRole:
            return .floatingTracked
        default:
            return .unmanaged
        }
    }
}
