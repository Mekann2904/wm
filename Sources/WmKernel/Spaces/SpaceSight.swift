import AppKit
import CoreGraphics
import Foundation
import WmCore

package enum SpaceSight {
    typealias ConnectionID = Int32
    typealias SpaceID = UInt64

    private static let libraryPaths: [String] = [
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    ]
    private static let handles = libraryPaths.compactMap { dlopen($0, RTLD_LAZY) }

    private static func function<T>(_ names: [String], as type: T.Type) -> T? {
        for handle in handles {
            for name in names {
                if let symbol = dlsym(handle, name) { return unsafeBitCast(symbol, to: type) }
            }
        }
        return nil
    }

    private static let connection = function(["CGSMainConnectionID", "SLSMainConnectionID"],
        as: (@convention(c) () -> ConnectionID).self)?()
    private static let active = function(["CGSGetActiveSpace", "SLSGetActiveSpace"],
        as: (@convention(c) (ConnectionID) -> SpaceID).self)
    private static let copyManaged = function(["CGSCopyManagedDisplaySpaces", "SLSCopyManagedDisplaySpaces"],
        as: (@convention(c) (ConnectionID) -> Unmanaged<CFArray>?).self)

    package static var activeSpaceOverride: Int?

    package static func activeSpaceID() -> Int? {
        if let activeSpaceOverride { return activeSpaceOverride }
        guard let connection, let active else { return nil }
        let id = active(connection)
        return id > 0 ? Int(exactly: id) : nil
    }

    private static let snapshotMemoTTL: CFTimeInterval = 0.05
    private static var snapshotMemoLock = NSLock()
    private static var snapshotMemo: (at: CFTimeInterval, key: String, value: Snapshot?)?

    static func invalidateSnapshotMemo() {
        snapshotMemoLock.lock()
        snapshotMemo = nil
        snapshotMemoLock.unlock()
    }

    private static func memoKey(_ monitors: [MonitorInfo]) -> String {
        monitors.map { "\($0.id):\($0.frame.x),\($0.frame.y),\($0.frame.width),\($0.frame.height)" }
            .joined(separator: "|")
    }

    package static func memoValid(
        _ cached: (at: CFTimeInterval, key: String, value: Snapshot?)?,
        key: String,
        now: CFTimeInterval
    ) -> Bool {
        guard let cached else { return false }
        return cached.key == key && now - cached.at < snapshotMemoTTL
    }

    static func snapshot(_ monitors: [MonitorInfo]) -> Snapshot? {
        let key = memoKey(monitors)
        snapshotMemoLock.lock()
        if memoValid(snapshotMemo, key: key, now: CFAbsoluteTimeGetCurrent()) {
            let value = snapshotMemo?.value
            snapshotMemoLock.unlock()
            return value
        }
        snapshotMemoLock.unlock()
        guard let connection, let copyManaged,
            let payload = copyManaged(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let value = decodeSnapshot(payload, monitors: monitors,
                              separateSpaces: NSScreen.screensHaveSeparateSpaces,
                              focusedSpace: activeSpaceID())
        snapshotMemoLock.lock()
        snapshotMemo = (CFAbsoluteTimeGetCurrent(), key, value)
        snapshotMemoLock.unlock()
        return value
    }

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

final class SpaceTracker {
    private var observer: NSObjectProtocol?

    init(onSpaceChange: @escaping () -> Void) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            SpaceSight.invalidateSnapshotMemo()
            onSpaceChange()
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
