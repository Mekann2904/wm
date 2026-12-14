import Foundation
import WmCore

/// The Space rules the kernel decides by: membership of a record, whether a write may pass while
/// the user is on another Space, and what a Space change does to the groups.
package enum SpaceSight {
    package enum Membership {
        case active
        case foreign
        case unknown
    }

    package static func membership(recordSpace: Int?, activeSpace: Int?) -> Membership {
        guard let activeSpace else { return .unknown }
        guard let recordSpace else { return .unknown }
        return recordSpace == activeSpace ? .active : .foreign
    }

    package static func writeAllowed(recordSpace: Int?, activeSpace: Int?) -> Bool {
        membership(recordSpace: recordSpace, activeSpace: activeSpace) != .foreign
    }

    package enum SpaceChangeKind {
        case `switch`
        case flip
    }

    package static func classifySpaceChange(
        currentSpace: Int?,
        newSpace: Int,
        spaceOfDisplay: [MonitorId: Int]
    ) -> SpaceChangeKind {
        guard let currentSpace, currentSpace != newSpace else { return .switch }
        var displayOfCurrent: MonitorId?
        var displayOfNew: MonitorId?
        for (display, space) in spaceOfDisplay {
            if space == currentSpace { displayOfCurrent = display }
            if space == newSpace { displayOfNew = display }
        }
        guard let displayOfCurrent, let displayOfNew, displayOfCurrent != displayOfNew else {
            return .switch
        }
        return .flip
    }

    package static func writeAllowed(
        recordSpace: Int?,
        recordDisplaySpace: Int?,
        activeSpace: Int?
    ) -> Bool {
        if let recordDisplaySpace {
            guard let recordSpace else { return true }
            return recordSpace == recordDisplaySpace
        }
        return writeAllowed(recordSpace: recordSpace, activeSpace: activeSpace)
    }
}
