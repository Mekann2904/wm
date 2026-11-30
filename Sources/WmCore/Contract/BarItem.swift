import AppKit

public enum BarSlot: Sendable {
    case leading
    case center
    case heading
    case section
    case body
}

public struct PopupTitle: Equatable {
    public let symbol: String
    public let label: String

    public init(symbol: String, label: String) {
        self.symbol = symbol
        self.label = label
    }
}

public enum BarPress: Sendable {
    case left
    case right
}

public protocol BarItem: NSView {
    var extent: CGFloat { get }
    var onExtentChanged: (() -> Void)? { get set }
    var popupTitle: PopupTitle? { get }
    func press(_ button: BarPress, at point: NSPoint)
    func shown()
    func hidden()
}

public extension BarItem {
    var popupTitle: PopupTitle? { nil }
    func press(_ button: BarPress, at point: NSPoint) {}
    func shown() {}
    func hidden() {}
}
