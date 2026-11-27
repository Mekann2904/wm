public protocol LayoutExtension: AnyObject {
    func expectsNewcomer(_ record: WindowRecord) -> Bool
    func interactionFrame() -> Box?
    func overlayDismissed()
}

public protocol InputExtension: AnyObject {
    func holdsFocus() -> Bool
    func releaseFocusHold()
}
