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

    package static func isFixedSize(_ element: AXUIElement) -> Bool {
        var sizeSettable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &sizeSettable) == .success,
            !sizeSettable.boolValue
        else { return false }
        var positionSettable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &positionSettable) == .success
        else { return false }
        return positionSettable.boolValue
    }

    package static func creationReadiness(subrole: String, frame: Box?) -> Bool {
        guard !subrole.isEmpty else { return false }
        guard let frame, frame.width > 0, frame.height > 0 else { return false }
        return true
    }

    package enum CreatedWindowOutcome {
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

    #if DEBUG
    /// The attribute reads of a suite in place of the AX messages, and the window id in place of
    /// the Window Server's; a suite reads what was asked.
    package nonisolated(unsafe) static var axReader: ((AXUIElement, [String]) -> [String?])?
    package nonisolated(unsafe) static var windowIDReader: ((AXUIElement) -> WindowId?)?
    #endif

    /// What the Window Server says of a window: its bounds, owner, layer and owner's pid.
    package typealias WindowInfo = (bounds: Box, ownerName: String, layer: Int, ownerPID: pid_t)

    /// Strings read from the element, one AX message for the lot (Dec 18: three attributes in one
    /// message cost 235 us where three messages cost 338). An attribute the element does not have
    /// answers nil, as a single read does.
    static func read(_ element: AXUIElement, _ attributes: [String]) -> [String?] {
        #if DEBUG
        if let reader = axReader { return reader(element, attributes) }
        #endif
        guard attributes.count > 1 else { return attributes.map { AXKernel.stringValue(element, $0) } }
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values) == .success,
            let list = values as? [AnyObject]
        else { return attributes.map { _ in nil } }
        return attributes.indices.map { $0 < list.count ? list[$0] as? String : nil }
    }

    /// `windowInfo` answers for a window id; the default asks the Window Server per id.
    package static func classifyCreated(
        _ element: AXUIElement,
        windowInfo: (WindowId) -> WindowInfo? = { AXKernel.windowServerInfo($0) }
    ) -> CreatedWindowOutcome {
        AXKernel.applyMessagingTimeout(element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        let answers = read(element, [kAXRoleAttribute as String, kAXSubroleAttribute as String])
        let role = answers[0] ?? ""
        let subrole = answers[1] ?? ""
        if isNonWindowRole(role) { return .unmanaged }
        var given: WindowId?
        #if DEBUG
        given = WindowClassification.windowIDReader?(element)
        #endif
        guard let id = given ?? AXKernel.windowIDIfWindow(role: role, element) else { return .warmup }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, pid != getpid() else {
            return .warmup
        }
        if isUnmanagedProcess(pid: pid) {
            return .unmanaged
        }
        guard let info = windowInfo(id),
            creationReadiness(subrole: subrole, frame: info.bounds)
        else { return .warmup }
        let ownerName = info.ownerName.isEmpty ? "pid \(pid)" : info.ownerName
        if fastPathTiled(subrole: subrole, layer: info.layer) {
            WindowElements.shared.remember(element, windowID: id, pid: pid)
            return .draft(
                NewWindowDraft(
                    windowID: id,
                    pid: pid,
                    ownerName: ownerName,
                    title: nil,
                    classification: .tiled,
                    frame: info.bounds,
                    isFixedSize: WindowClassification.isFixedSize(element)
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
        let title = read(element, [kAXTitleAttribute as String])[0]
        WindowElements.shared.remember(element, windowID: id, pid: pid)
        return .draft(
            NewWindowDraft(
                windowID: id,
                pid: pid,
                ownerName: ownerName,
                title: title,
                classification: classification,
                frame: info.bounds,
                isFixedSize: classification == .tiled && WindowClassification.isFixedSize(element)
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
