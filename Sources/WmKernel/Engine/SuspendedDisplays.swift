import Foundation
import WmCore

struct SuspendedDisplays {
    enum Cause: String, Equatable {
        case awaitingConfirmation
        case nonUserSpace
        case unknownTopology
    }

    private var causes: [MonitorId: Cause] = [:]

    init() {}

    var isEmpty: Bool { causes.isEmpty }

    var ids: Set<MonitorId> { Set(causes.keys) }

    var hasUnknownTopology: Bool { causes.values.contains(.unknownTopology) }

    func contains(_ id: MonitorId) -> Bool { causes[id] != nil }

    func cause(of id: MonitorId) -> Cause? { causes[id] }

    func subtracting(_ other: SuspendedDisplays) -> Set<MonitorId> {
        ids.subtracting(other.ids)
    }

    func sorted() -> [MonitorId] { causes.keys.sorted() }

    mutating func suspend(_ id: MonitorId, because cause: Cause) {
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
    static func == (lhs: SuspendedDisplays, rhs: SuspendedDisplays) -> Bool {
        lhs.causes == rhs.causes
    }
}

extension SuspendedDisplays: ExpressibleByArrayLiteral {
    init(arrayLiteral elements: MonitorId...) {
        for id in elements {
            causes[id] = .awaitingConfirmation
        }
    }
}
