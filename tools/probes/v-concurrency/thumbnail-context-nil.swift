import CoreGraphics
import Foundation

let layout = CGBitmapInfo(
    rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
)
let space = CGColorSpaceCreateDeviceRGB()

func context(width: Int, height: Int) -> CGContext? {
    let data = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    defer { data.deallocate() }
    return CGContext(
        data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: layout.rawValue
    )
}

let reachable = [(1, 1), (1, 2), (2, 1), (160, 200), (1600, 1600), (4095, 4095), (Int(Int32.max) / 4, 1), (1, Int(Int32.max) / 4)]
for (width, height) in reachable {
    print("\(width)x\(height): \(context(width: width, height: height) == nil ? "nil" : "context")")
}
let excluded = [(0, 1), (1, 0), (-1, 4)]
for (width, height) in excluded {
    print("\(width)x\(height): \(context(width: width, height: height) == nil ? "nil" : "context")")
}
