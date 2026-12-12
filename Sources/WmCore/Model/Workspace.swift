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
    public internal(set) var id: Int
    public internal(set) var grid: WorkspaceGrid = .on
    public internal(set) var state = WorkspaceState()
    public internal(set) var floating: [WindowId: Box] = [:]
    public internal(set) var overlayRetreat = false
    public internal(set) var graftedFrom: String?
    public internal(set) var graftedOriginID: Int?
    public internal(set) var wasActiveOnOrigin = false

    public init(id: Int) {
        self.id = id
    }
}
