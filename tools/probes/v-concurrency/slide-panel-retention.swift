import AppKit
import CoreGraphics
import QuartzCore

final class WeakImage {
    weak var image: CGImage?

    init(_ image: CGImage?) { self.image = image }
}

let bitmap = CGContext(
    data: nil, width: 2560, height: 1440, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
var image: CGImage? = bitmap.makeImage()
let held = WeakImage(image)
print("wallpaper \(held.image!.width)x\(held.image!.height) = \(held.image!.bytesPerRow * held.image!.height / 1048576) MiB")
let frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.isOpaque = true
panel.backgroundColor = .black
panel.level = .floating
panel.ignoresMouseEvents = true
panel.hasShadow = false
panel.hidesOnDeactivate = false
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
view.wantsLayer = true
view.layer = CALayer()
view.layer?.backgroundColor = NSColor.black.cgColor
view.layer?.masksToBounds = true
panel.contentView = view
let root = view.layer!
var layer: CALayer? = CALayer()
layer!.contents = image
layer!.contentsGravity = .resizeAspectFill
layer!.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
root.addSublayer(layer!)
var animatedLayers = [layer!]
image = nil
layer = nil
print("during the slide: sublayers=\(root.sublayers?.count ?? 0) image alive=\(held.image != nil)")
panel.orderOut(nil)
animatedLayers.removeAll()
print("after finishActive (orderOut, animatedLayers.removeAll): sublayers=\(root.sublayers?.count ?? 0) image alive=\(held.image != nil)")
autoreleasepool { root.sublayers?.forEach { $0.removeFromSuperlayer() } }
CATransaction.flush()
print("after beginPresentation's clear: sublayers=\(root.sublayers?.count ?? 0) image alive=\(held.image != nil)")
