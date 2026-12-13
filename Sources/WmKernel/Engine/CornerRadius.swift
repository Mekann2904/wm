import Foundation
import WmCore

extension Engine {
    package static func resolvedCornerRadius(
        defaultRadius: Double,
        overrides: [String: Double],
        serverRadius: Double?,
        bundleIdentifier: String?,
        ownerName: String?
    ) -> Double {
        if let bundleIdentifier, let radius = overrides[bundleIdentifier] {
            return radius
        }
        if let ownerName, let radius = overrides[ownerName] {
            return radius
        }
        if let serverRadius {
            return serverRadius
        }
        return defaultRadius
    }

    package func cornerRadius(for id: WindowId?) -> Double {
        guard let id, let record = catalog.records[id] else {
            return config.border.cornerRadius
        }
        return Engine.resolvedCornerRadius(
            defaultRadius: config.border.cornerRadius,
            overrides: config.border.cornerRadiusOverrides,
            serverRadius: record.serverCornerRadius(read: { platform.windowCornerRadius(id) }),
            bundleIdentifier: record.resolvedBundleIdentifier(),
            ownerName: record.ownerName
        )
    }
}
