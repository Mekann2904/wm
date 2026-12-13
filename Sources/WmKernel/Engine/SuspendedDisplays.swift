import Foundation
import WmCore

package struct SuspendedDisplays {
    package enum Cause: String, Equatable {
        case awaitingConfirmation
        case nonUserSpace
        case unknownTopology
    }

    private var causes: [MonitorId: Cause] = [:]

    init() {}

    package var isEmpty: Bool { causes.isEmpty }

    package var ids: Set<MonitorId> { Set(causes.keys) }

    package var hasUnknownTopology: Bool { causes.values.contains(.unknownTopology) }

    package func contains(_ id: MonitorId) -> Bool { causes[id] != nil }

    package func cause(of id: MonitorId) -> Cause? { causes[id] }

    func subtracting(_ other: SuspendedDisplays) -> Set<MonitorId> {
        ids.subtracting(other.ids)
    }

    func sorted() -> [MonitorId] { causes.keys.sorted() }

    package mutating func suspend(_ id: MonitorId, because cause: Cause) {
        causes[id] = cause
    }

    mutating func resume(_ id: MonitorId) {
        causes[id] = nil
    }

    mutating func replaceAll(_ next: [MonitorId: Cause]) {
        causes = next
    }
}

extension SuspendedDisplays: Equatable {
    package static func == (lhs: SuspendedDisplays, rhs: SuspendedDisplays) -> Bool {
        lhs.causes == rhs.causes
    }
}

extension SuspendedDisplays: ExpressibleByArrayLiteral {
    package init(arrayLiteral elements: MonitorId...) {
        for id in elements {
            causes[id] = .awaitingConfirmation
        }
    }
}
