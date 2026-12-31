import Foundation

/// A modal key layer a plugin owns. While `keyCode` is held with no modifier
/// pressed, `request` answers the request for every other key that goes down;
/// nil leaves that key to the app. A hold shorter than `window` that used no
/// key re-posts the tap, so the key's own input-method switch survives.
public struct PluginHoldSpec {
    public let keyCode: UInt16
    public let window: Double
    public let singlePressKeys: Set<UInt16>
    public let request: (UInt16) -> Ipc.Request?

    public init(
        keyCode: UInt16, window: Double, singlePressKeys: Set<UInt16> = [],
        request: @escaping (UInt16) -> Ipc.Request?
    ) {
        self.singlePressKeys = singlePressKeys
        self.keyCode = keyCode
        self.window = window
        self.request = request
    }
}
