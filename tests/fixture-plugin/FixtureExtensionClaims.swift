import WmCore

/// The fixture's layout extension: counts what the kernel asks of the claimant.
public final class FixtureLayout: LayoutExtension {
    public private(set) var newcomers: [WindowId] = []
    public private(set) var dismissals = 0
    public private(set) var interactionAsks = 0
    /// Whether the next newcomer is the extension's to place.
    public var takesNewcomers = false

    public init() {}

    public func expectsNewcomer(_ record: WindowRecord) -> Bool {
        newcomers.append(record.windowID)
        return takesNewcomers
    }

    public func interactionFrame() -> Box? {
        interactionAsks += 1
        return nil
    }

    public func overlayDismissed() {
        dismissals += 1
    }
}

/// The fixture's input extension: counts the kernel's focus asks.
public final class FixtureInput: InputExtension {
    public private(set) var holdAsks = 0
    public private(set) var releases = 0
    /// Whether the extension holds the focus, as CapsOverlay does while it shows.
    public var holds = false

    public init() {}

    public func holdsFocus() -> Bool {
        holdAsks += 1
        return holds
    }

    public func releaseFocusHold() {
        releases += 1
    }
}
