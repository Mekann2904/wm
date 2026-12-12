import Foundation
import WmCore

/// The dock's slots: which window each slot shows, which slot is selected, and whether the
/// dock stands open.
struct PanelState: Codable {
    var windows: [Int: WindowId] = [:]
    var selected: Int = 0
    var open: Bool = false
}

/// How many times in a row a slot's window was closed, and when the slot last took one.
struct PanelCloseStreak {
    var closes: Int
    var dockedAt: CFAbsoluteTime
}

/// What the user asks of the dock.
enum PanelAction {
    case on, off, toggle
}
