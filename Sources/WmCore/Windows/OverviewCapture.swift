import CoreGraphics

/// A window's picture stream, as the overview draws it: the capture's latest frame,
/// read under the capture's lock. `image()` says whether there is one: its pixels belong to
/// the card, and the next frame fills them. A picture that is drawn goes through `withImage`.
public protocol OverviewCapture: AnyObject {
    func image() -> CGImage?
    func withImage<T>(_ body: (CGImage) -> T) -> T?
}
