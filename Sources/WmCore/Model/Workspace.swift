import Foundation

/// Whether a workspace lays its windows out in columns or lets each sit where it is. Off, the
/// layout that comes back is carried in the value and every member floats.
public enum WorkspaceGrid: Equatable {
    case on
    case off(kept: WorkspaceState)

    public var isOn: Bool {
        switch self {
        case .on: true
        case .off: false
        }
    }

    public var kept: WorkspaceState? {
        switch self {
        case .on: nil
        case .off(let kept): kept
        }
    }
}

public final class Workspace {
    public package(set) var id: Int
    public package(set) var grid: WorkspaceGrid = .on
    public package(set) var state = WorkspaceState()
    public package(set) var floating: [WindowId: Box] = [:]
    public package(set) var overlayRetreat = false
    public package(set) var graftedFrom: String?
    public package(set) var graftedOriginID: Int?
    public package(set) var wasActiveOnOrigin = false

    public init(id: Int) {
        self.id = id
    }
}
