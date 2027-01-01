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

    static func sizing(_ element: AXUIElement, steam: Bool, title: String?) -> WindowSizing {
        if steam && title == "Steam" && SteamResize.available {
            return .minimum(CGSize(width: 1010, height: 600))
        }
        return isFixedSize(element) ? .fixed : .standard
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

    private struct ProcessMetadata {
        let unmanaged: Bool
        let wine: WineProcess?
        let bundleIdentifier: String?
        let observedAt: CFAbsoluteTime
    }

    private static let processCacheLock = NSLock()
    private static var processCache: [pid_t: ProcessMetadata] = [:]
    private static let processCacheTTL: CFTimeInterval = 60

    package static func forgetProcess(pid: pid_t) {
        processCacheLock.lock()
        processCache[pid] = nil
        processCacheLock.unlock()
    }

    package static func clearProcessCache() {
        processCacheLock.lock()
        processCache.removeAll()
        processCacheLock.unlock()
    }

    private static func processMetadata(pid: pid_t) -> ProcessMetadata {
        let now = CFAbsoluteTimeGetCurrent()
        processCacheLock.lock()
        if let cached = processCache[pid], now - cached.observedAt < processCacheTTL {
            processCacheLock.unlock()
            return cached
        }
        processCacheLock.unlock()
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            return ProcessMetadata(unmanaged: false, wine: nil, bundleIdentifier: nil, observedAt: now)
        }
        let bundleID = app.bundleIdentifier
        let wine = isWineExecutableName(app.executableURL?.lastPathComponent ?? "") ? WineProcess.read(pid) : nil
        let unmanaged = systemPromptBundleIdentifiers.contains(bundleID ?? "") || (wine != nil && wine != .steam)
        let metadata = ProcessMetadata(unmanaged: unmanaged, wine: wine, bundleIdentifier: bundleID, observedAt: now)
        processCacheLock.lock()
        if processCache.count >= 256 { processCache.removeAll(keepingCapacity: true) }
        processCache[pid] = metadata
        processCacheLock.unlock()
        return metadata
    }

    static func wineProcess(pid: pid_t) -> WineProcess? {
        processMetadata(pid: pid).wine
    }

    package static func layoutSubrole(_ raw: String, title: String?, steam: Bool) -> String {
        // Wine's borderless Steam library has no standard title-bar controls.
        steam && raw == kAXUnknownSubrole as String && title == "Steam" ? kAXStandardWindowSubrole : raw
    }

    static func canManageSteamWindow(_ element: AXUIElement, subrole: String) -> Bool {
        guard subrole == kAXStandardWindowSubrole,
            AXKernel.boolValue(element, kAXFullScreenAttribute as String) != true else { return false }
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &writable) == .success
            && writable.boolValue
    }

    package static func isUnmanagedProcess(pid: pid_t) -> Bool {
        processMetadata(pid: pid).unmanaged
    }

    static func isSystemPrompt(pid: pid_t) -> Bool {
        guard let bundleID = processMetadata(pid: pid).bundleIdentifier else { return false }
        return systemPromptBundleIdentifiers.contains(bundleID)
    }

    package static func isNonWindowRole(_ role: String) -> Bool {
        !role.isEmpty && role != kAXWindowRole as String
    }

    package static func isCandidateSubrole(_ subrole: String) -> Bool {
        switch subrole {
        case kAXStandardWindowSubrole,
            kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, "AXUtilityWindow",
            kAXSheetRole:
            return true
        default:
            return false
        }
    }

    #if DEBUG
    /// The attribute reads of a suite in place of the AX messages, and the window id in place of
    /// the Window Server's; a suite reads what was asked.
    package nonisolated(unsafe) static var axReader: ((AXUIElement, [String]) -> [String?])?
    package nonisolated(unsafe) static var windowIDReader: ((AXUIElement) -> WindowId?)?
    #endif

    /// What the Window Server says of a window: its bounds, owner, layer and owner's pid.
    package typealias WindowInfo = (bounds: Box, ownerName: String, layer: Int, ownerPID: pid_t)

    private static let createdAttributeNames: [String] = [
        kAXRoleAttribute as String,
        kAXSubroleAttribute as String,
        kAXTitleAttribute as String,
    ]
    private static let createdAttributeCFArray: CFArray = [
        kAXRoleAttribute as CFString,
        kAXSubroleAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXSizeAttribute as CFString,
    ] as CFArray
    private static let stringTypeID = CFStringGetTypeID()
    private static let axValueTypeID = AXValueGetTypeID()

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

    /// Reads role, subrole, title and size in one AX message without bridging a fresh attribute array.
    private static func readCreatedAttributes(
        _ element: AXUIElement
    ) -> (role: String, subrole: String, title: String?, size: CGSize?) {
        #if DEBUG
        if let reader = axReader {
            let answers = reader(element, createdAttributeNames)
            return (
                answers.count > 0 ? (answers[0] ?? "") : "",
                answers.count > 1 ? (answers[1] ?? "") : "",
                answers.count > 2 ? answers[2] : nil,
                nil
            )
        }
        #endif
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, createdAttributeCFArray, [], &values) == .success,
            let array = values
        else { return ("", "", nil, nil) }
        let count = CFArrayGetCount(array)
        let stringTypeID = Self.stringTypeID
        @inline(__always)
        func stringAt(_ index: Int) -> String? {
            guard index < count, let ptr = CFArrayGetValueAtIndex(array, index) else { return nil }
            let ref = Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
            guard CFGetTypeID(ref) == stringTypeID else { return nil }
            return unsafeBitCast(ref, to: CFString.self) as String
        }
        var axSize: CGSize?
        if count > 3, let ptr = CFArrayGetValueAtIndex(array, 3) {
            let ref = Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
            if CFGetTypeID(ref) == Self.axValueTypeID {
                var size = CGSize.zero
                if AXValueGetValue(unsafeBitCast(ref, to: AXValue.self), .cgSize, &size),
                    size.width > 0, size.height > 0
                {
                    axSize = size
                }
            }
        }
        return (stringAt(0) ?? "", stringAt(1) ?? "", stringAt(2), axSize)
    }

    /// Result of the AX-only phase of created-window classification, before asking WindowServer.
    package struct CreatedPrecheck {
        let windowID: WindowId
        let pid: pid_t
        let subrole: String
        let title: String?
        let bundleIdentifier: String?
        /// Pre-read on the application's lane for standard windows so fast-path completion needs
        /// zero extra AX IPC after `windowServerInfo` returns.
        let standardSizing: WindowSizing?
    }

    package enum CreatedPrecheckOutcome {
        case ready(CreatedPrecheck)
        case unmanaged(windowID: WindowId?, pid: pid_t)
        case warmup
    }

    /// Runs the AX-only checks for a newly created window without touching WindowServer, so
    /// title-bar mirrors and non-candidate dialogs reject in sub-millisecond time and real windows
    /// can query WindowServer off the application's serial lane.
    package static func precheckCreated(
        _ element: AXUIElement,
        knownID: WindowId? = nil
    ) -> CreatedPrecheckOutcome {
        AXKernel.applyMessagingTimeout(element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        let (role, rawSubrole, title, axSize) = readCreatedAttributes(element)
        if isNonWindowRole(role) { return .unmanaged(windowID: knownID, pid: 0) }
        guard !role.isEmpty else { return .warmup }
        var given = knownID
        #if DEBUG
        if given == nil { given = WindowClassification.windowIDReader?(element) }
        #endif
        guard let id = given ?? AXKernel.windowIDIfWindow(role: role, element) else { return .warmup }
        guard !rawSubrole.isEmpty else { return .warmup }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, pid != getpid() else {
            return isCandidateSubrole(rawSubrole) ? .warmup : .unmanaged(windowID: id, pid: pid)
        }
        let process = processMetadata(pid: pid)
        let subrole = layoutSubrole(rawSubrole, title: title, steam: process.wine == .steam)
        guard isCandidateSubrole(subrole) else { return .unmanaged(windowID: id, pid: pid) }
        if process.unmanaged || (process.wine == .steam && !canManageSteamWindow(element, subrole: subrole)) {
            return .unmanaged(windowID: id, pid: pid)
        }
        // Reject macOS 26 title-bar control mirrors before querying WindowServer, avoiding 500 ms
        // WindowServer fence stalls on floods of transient AXDialog mirrors.
        if subrole == kAXDialogSubrole, let axSize {
            let sizeBox = Box(x: 0, y: 0, width: Double(axSize.width), height: Double(axSize.height))
            if isThemeWidgetControlMirror(subrole: subrole, bounds: sizeBox, childBundleIdentifiers: []) {
                return .unmanaged(windowID: id, pid: pid)
            }
            if sizeBox.width <= 100, sizeBox.height <= 50,
                isThemeWidgetControlMirror(
                    subrole: subrole,
                    bounds: sizeBox,
                    childBundleIdentifiers: childBundleIdentifiers(of: element)
                )
            {
                return .unmanaged(windowID: id, pid: pid)
            }
        }
        let standardSizing: WindowSizing? = subrole == kAXStandardWindowSubrole
            ? sizing(element, steam: process.wine == .steam, title: title)
            : nil
        return .ready(
            CreatedPrecheck(
                windowID: id,
                pid: pid,
                subrole: subrole,
                title: title,
                bundleIdentifier: process.bundleIdentifier,
                standardSizing: standardSizing
            )
        )
    }

    /// Completes classification once `info` has returned from WindowServer. For standard windows
    /// on layer 0 (`fastPathTiled`), this performs zero AX IPC and can run safely off the lane.
    package static func finishCreated(
        _ element: AXUIElement,
        precheck: CreatedPrecheck,
        info: WindowInfo?
    ) -> CreatedWindowOutcome {
        guard let info,
            creationReadiness(subrole: precheck.subrole, frame: info.bounds)
        else { return .warmup }
        let id = precheck.windowID
        let pid = precheck.pid
        let ownerName = info.ownerName.isEmpty ? "pid \(pid)" : info.ownerName
        if fastPathTiled(subrole: precheck.subrole, layer: info.layer) {
            WindowElements.shared.remember(element, windowID: id, pid: pid)
            return .draft(
                NewWindowDraft(
                    windowID: id,
                    pid: pid,
                    ownerName: ownerName,
                    title: precheck.title,
                    classification: .tiled,
                    frame: info.bounds,
                    sizing: precheck.standardSizing ?? .standard,
                    bundleIdentifier: precheck.bundleIdentifier
                )
            )
        }
        let classification = classify(
            subrole: precheck.subrole,
            layer: info.layer,
            bounds: info.bounds,
            element: element
        )
        Trace.log(
            "classify id=\(id) pid=\(pid) owner=\(ownerName) subrole=\(precheck.subrole) layer=\(info.layer) -> \(classification)"
        )
        guard classification != .unmanaged else { return .unmanaged }
        WindowElements.shared.remember(element, windowID: id, pid: pid)
        return .draft(
            NewWindowDraft(
                windowID: id,
                pid: pid,
                ownerName: ownerName,
                title: precheck.title,
                classification: classification,
                frame: info.bounds,
                sizing: classification == .tiled && isFixedSize(element) ? .fixed : .standard,
                bundleIdentifier: precheck.bundleIdentifier
            )
        )
    }

    /// `windowInfo` answers for a window id; the default asks the Window Server per id.
    package static func classifyCreated(
        _ element: AXUIElement,
        knownID: WindowId? = nil,
        windowInfo: (WindowId) -> WindowInfo? = { AXKernel.windowServerInfo($0) }
    ) -> CreatedWindowOutcome {
        switch precheckCreated(element, knownID: knownID) {
        case .unmanaged:
            return .unmanaged
        case .warmup:
            return .warmup
        case .ready(let precheck):
            return finishCreated(element, precheck: precheck, info: windowInfo(precheck.windowID))
        }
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
