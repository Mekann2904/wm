import AppKit

public enum BarSlot: Sendable {
    case leading
    case center
    case heading
    case section
    case body
}

public enum BarPress: Sendable {
    case left
    case right
}

public protocol BarItem: NSView {
    var extent: CGFloat { get }
    var onExtentChanged: (() -> Void)? { get set }
    func press(_ button: BarPress, at point: NSPoint)
    func shown()
    func hidden()
}

public extension BarItem {
    func press(_ button: BarPress, at point: NSPoint) {}
    func shown() {}
    func hidden() {}
}
