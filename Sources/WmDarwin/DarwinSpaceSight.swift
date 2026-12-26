import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The machine's Space answers behind `PlatformPort`: SkyLight's display Spaces and the active
/// Space, read through a short memo the watch invalidates on a Space change.
extension SpaceSight {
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

    package static func activeSpaceID() -> Int? {
        guard let connection, let active else { return nil }
        let id = active(connection)
        return id > 0 ? Int(exactly: id) : nil
    }

    private struct MonitorKey: Equatable {
        let id: MonitorId
        let frame: Box
    }

    private static let snapshotMemoTTL: CFTimeInterval = 0.05
    private static let snapshotMemoLock = UnfairLock()
    private static var snapshotMemo: (at: CFTimeInterval, monitors: [MonitorKey], value: Snapshot?)?
    private static var snapshotMemoGeneration = 0

    package static func invalidateSnapshotMemo() {
        snapshotMemoLock.lock()
        snapshotMemo = nil
        snapshotMemoGeneration &+= 1
        snapshotMemoLock.unlock()
    }

    private static func monitorsMatch(_ monitors: [MonitorInfo], _ keys: [MonitorKey]) -> Bool {
        guard monitors.count == keys.count else { return false }
        for index in monitors.indices {
            if monitors[index].id != keys[index].id || monitors[index].frame != keys[index].frame {
                return false
            }
        }
        return true
    }

    package static func memoValid(
        _ cached: (at: CFTimeInterval, key: String, value: Snapshot?)?,
        key: String,
        now: CFTimeInterval
    ) -> Bool {
        guard let cached else { return false }
        return cached.key == key && now - cached.at < snapshotMemoTTL
    }

    #if DEBUG
    /// Copies and decodes the Space list in a suite, in place of the Window Server.
    package nonisolated(unsafe) static var snapshotCopier: (() -> Snapshot?)?
    #endif

    private static func copySnapshot(_ monitors: [MonitorInfo]) -> Snapshot? {
        #if DEBUG
        if let copier = snapshotCopier { return copier() }
        #endif
        guard let connection, let copyManaged,
            let payload = copyManaged(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return decodeSnapshot(payload, monitors: monitors,
                              separateSpaces: NSScreen.screensHaveSeparateSpaces,
                              focusedSpace: activeSpaceID())
    }

    package static func snapshot(_ monitors: [MonitorInfo]) -> Snapshot? {
        let now = CFAbsoluteTimeGetCurrent()
        snapshotMemoLock.lock()
        if let cached = snapshotMemo, now - cached.at < snapshotMemoTTL,
            monitorsMatch(monitors, cached.monitors)
        {
            let value = cached.value
            snapshotMemoLock.unlock()
            return value
        }
        let generation = snapshotMemoGeneration
        snapshotMemoLock.unlock()
        let value = copySnapshot(monitors)
        let keys = monitors.map { MonitorKey(id: $0.id, frame: $0.frame) }
        snapshotMemoLock.lock()
        // A copy that began before an invalidation began before the Space changed (Dec 18): kept
        // under a fresh time, it would answer the Space that left for the 50 ms of the memo.
        if snapshotMemoGeneration == generation {
            snapshotMemo = (CFAbsoluteTimeGetCurrent(), keys, value)
        }
        snapshotMemoLock.unlock()
        return value
    }
}
