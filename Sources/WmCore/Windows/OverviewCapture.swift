import CoreGraphics

/// A window's picture stream, as the overview draws it: the capture's latest frame,
/// read under the capture's lock.
public protocol OverviewCapture: AnyObject {
    func image() -> CGImage?
    func withImage<T>(_ body: (CGImage) -> T) -> T?
}
