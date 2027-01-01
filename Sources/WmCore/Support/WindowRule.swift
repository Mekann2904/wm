import Foundation

package struct WindowRule: Equatable {
    private let appID: String
    private let owner: String
    private let title: String
    package let classification: WindowClass

    init?(_ table: PluginSettings) {
        let keys = table.unread
        appID = table.string("app-id", default: "")
        owner = table.string("owner", default: "")
        title = table.string("title-contains", default: "")
        let action = table.string("action", default: "")
        guard table.issues.isEmpty else { return nil }
        for (key, value) in [("app-id", appID), ("owner", owner), ("title-contains", title)]
        where keys.contains(key) && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            table.fail(key, "a window selector cannot be empty")
        }
        if keys.isDisjoint(with: ["app-id", "owner", "title-contains"]) {
            table.reject("a window rule needs app-id, owner or title-contains")
        }
        switch action {
        case "tile": classification = .tiled
        case "float": classification = .floatingTracked
        case "ignore": classification = .unmanaged
        default:
            table.fail("action", "action must be tile, float or ignore")
            return nil
        }
        guard table.report.isEmpty else { return nil }
    }

    package func matches(_ record: WindowRecord) -> Bool {
        record.classification != .unmanaged
            && (owner.isEmpty || owner == record.ownerName)
            && (title.isEmpty || record.title.contains(title))
            && (appID.isEmpty || appID == record.resolvedBundleIdentifier())
    }
}

extension WindowRecord {
    package func classified(as target: WindowClass) -> WindowRecord {
        guard classification != target else { return self }
        return WindowRecord(
            windowID: windowID, pid: pid, ownerName: ownerName, title: title,
            classification: target, frame: frame, isNativeFullscreen: isNativeFullscreen,
            createdAt: createdAt, sizing: sizing, bundleIdentifier: resolvedBundleIdentifier())
    }
}
