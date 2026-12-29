import CoreFoundation
import Foundation
import WmCore

extension SpaceSight {
    package struct DisplaySpace: Equatable {
        package let id: Int
        package let isUserSpace: Bool
        /// The Space's own UUID. macOS can hand the same logical Space a new ManagedSpaceID while
        /// keeping this UUID; the id is then only the current name of that Space.
        package let uuid: String?

        package init(id: Int, isUserSpace: Bool, uuid: String? = nil) {
            self.id = id
            self.isUserSpace = isUserSpace
            self.uuid = uuid.flatMap { UUID(uuidString: $0)?.uuidString ?? $0 }
        }

    }

    package struct Snapshot: Equatable {
        package let displays: [MonitorId: DisplaySpace]
        let focusedSpace: Int?
        let separateSpaces: Bool
        let listedSpaceIDs: Set<Int>

        package init(displays: [MonitorId: DisplaySpace], focusedSpace: Int?, separateSpaces: Bool,
                     listedSpaceIDs: Set<Int> = []) {
            self.displays = displays
            self.focusedSpace = focusedSpace
            self.separateSpaces = separateSpaces
            self.listedSpaceIDs = listedSpaceIDs
        }

    }

    package static func decodeSnapshot(_ payload: [[String: Any]], monitors: [MonitorInfo],
                               separateSpaces: Bool, focusedSpace: Int?) -> Snapshot? {
        guard !payload.isEmpty, !monitors.isEmpty else { return nil }
        func integer(_ value: Any?, positive: Bool = false) -> Int? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                let unsigned = UInt64(number.stringValue), let result = Int(exactly: unsigned),
                !positive || result > 0 else { return nil }
            return result
        }
        var listedSpaceIDs = Set<Int>()
        func space(_ display: [String: Any]) -> DisplaySpace? {
            guard let current = display["Current Space"] as? [String: Any],
                let id = integer(current["ManagedSpaceID"], positive: true),
                let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            var matching: [String: Any]?
            for entry in spaces {
                guard let listedID = integer(entry["ManagedSpaceID"], positive: true) else { return nil }
                listedSpaceIDs.insert(listedID)
                if listedID == id {
                    guard matching == nil else { return nil }
                    matching = entry
                }
            }
            guard let matching, let type = integer(matching["type"]) else { return nil }
            return DisplaySpace(id: id, isUserSpace: type == 0, uuid: matching["uuid"] as? String)
        }
        var decoded: [MonitorId: DisplaySpace] = [:]
        var identifiers = Set<String>()
        var shared: DisplaySpace?
        for display in payload {
            guard let identifier = display["Display Identifier"] as? String,
                identifiers.insert(identifier.lowercased()).inserted,
                let current = space(display) else { return nil }
            if identifier == "Main" {
                guard !separateSpaces, payload.count == 1 else { return nil }
            } else {
                guard let uuid = UUID(uuidString: identifier)?.uuidString,
                    let monitor = monitors.first(where: { $0.uuid.flatMap(UUID.init(uuidString:))?.uuidString == uuid }),
                    decoded[monitor.id] == nil else { return nil }
                decoded[monitor.id] = current
            }
            if !separateSpaces {
                guard shared == nil || shared == current else { return nil }
                shared = current
            }
        }
        if !separateSpaces, let shared {
            decoded = Dictionary(uniqueKeysWithValues: monitors.map { ($0.id, shared) })
        }
        guard decoded.count == monitors.count else { return nil }
        return Snapshot(displays: decoded, focusedSpace: focusedSpace, separateSpaces: separateSpaces,
                        listedSpaceIDs: listedSpaceIDs)
    }
}
