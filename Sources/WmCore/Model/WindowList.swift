import CoreGraphics
import Foundation

/// One window as the window server lists it: an id, an owner, a layer and a frame, with no AX element.
public struct CGWindowSnapshot {
    public let id: WindowId
    public let pid: pid_t
    public let layer: Int
    public let ownerName: String?
    public let bounds: Box?
    public let onScreen: Bool
    package init(id: WindowId, pid: pid_t, layer: Int, ownerName: String?, bounds: Box?, onScreen: Bool) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.ownerName = ownerName
        self.bounds = bounds
        self.onScreen = onScreen
    }
}

public enum WindowList {
    private static let dictTypeID = CFDictionaryGetTypeID()
    private static let numberTypeID = CFNumberGetTypeID()
    private static let boolTypeID = CFBooleanGetTypeID()
    private static let stringTypeID = CFStringGetTypeID()
    private static let boundsKeyX: CFString = "X" as CFString
    private static let boundsKeyY: CFString = "Y" as CFString
    private static let boundsKeyW: CFString = "Width" as CFString
    private static let boundsKeyH: CFString = "Height" as CFString

    /// The decode of the window server's list; asking the server stays with the kernel.
    /// Reads CoreFoundation dictionaries directly so no NSArray/NSDictionary bridging or
    /// dynamic Swift casts run per window.
    public static func parse(_ raw: CFArray) -> [CGWindowSnapshot] {
        let count = CFArrayGetCount(raw)
        guard count > 0 else { return [] }
        var snapshots: [CGWindowSnapshot] = []
        snapshots.reserveCapacity(count)

        let dictTypeID = Self.dictTypeID
        let numberTypeID = Self.numberTypeID
        let boolTypeID = Self.boolTypeID
        let stringTypeID = Self.stringTypeID

        let numberKey = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()
        let pidKey = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
        let layerKey = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let ownerKey = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
        let onScreenKey = Unmanaged.passUnretained(kCGWindowIsOnscreen).toOpaque()

        let keyX = Unmanaged.passUnretained(Self.boundsKeyX).toOpaque()
        let keyY = Unmanaged.passUnretained(Self.boundsKeyY).toOpaque()
        let keyW = Unmanaged.passUnretained(Self.boundsKeyW).toOpaque()
        let keyH = Unmanaged.passUnretained(Self.boundsKeyH).toOpaque()

        var ownerPtr0: UnsafeRawPointer?
        var ownerStr0: String?
        var ownerPtr1: UnsafeRawPointer?
        var ownerStr1: String?
        var ownerPtr2: UnsafeRawPointer?
        var ownerStr2: String?
        var ownerPtr3: UnsafeRawPointer?
        var ownerStr3: String?

        @inline(__always)
        func doubleFromDict(_ dict: CFDictionary, _ key: UnsafeRawPointer) -> Double? {
            guard let ptr = CFDictionaryGetValue(dict, key) else { return nil }
            let ref = Unmanaged<CFTypeRef>.fromOpaque(ptr).takeUnretainedValue()
            guard CFGetTypeID(ref) == numberTypeID else { return nil }
            var value: Double = 0
            return CFNumberGetValue(unsafeBitCast(ref, to: CFNumber.self), .doubleType, &value) ? value : nil
        }

        for index in 0..<count {
            guard let entryPtr = CFArrayGetValueAtIndex(raw, index) else { continue }
            let entryRef = Unmanaged<CFTypeRef>.fromOpaque(entryPtr).takeUnretainedValue()
            guard CFGetTypeID(entryRef) == dictTypeID else { continue }
            let dict = unsafeBitCast(entryRef, to: CFDictionary.self)

            guard let idPtr = CFDictionaryGetValue(dict, numberKey) else { continue }
            let idRef = Unmanaged<CFTypeRef>.fromOpaque(idPtr).takeUnretainedValue()
            guard CFGetTypeID(idRef) == numberTypeID else { continue }
            var idValue: Int64 = 0
            guard CFNumberGetValue(unsafeBitCast(idRef, to: CFNumber.self), .sInt64Type, &idValue) else {
                continue
            }

            var bounds: Box?
            if let boundsPtr = CFDictionaryGetValue(dict, boundsKey) {
                let boundsRef = Unmanaged<CFTypeRef>.fromOpaque(boundsPtr).takeUnretainedValue()
                if CFGetTypeID(boundsRef) == dictTypeID {
                    let bDict = unsafeBitCast(boundsRef, to: CFDictionary.self)
                    if let bx = doubleFromDict(bDict, keyX),
                        let by = doubleFromDict(bDict, keyY),
                        let bw = doubleFromDict(bDict, keyW),
                        let bh = doubleFromDict(bDict, keyH)
                    {
                        bounds = Box(x: bx, y: by, width: bw, height: bh)
                    } else {
                        var rect = CGRect.zero
                        if CGRectMakeWithDictionaryRepresentation(bDict, &rect) {
                            bounds = Box(
                                x: rect.origin.x, y: rect.origin.y,
                                width: rect.size.width, height: rect.size.height
                            )
                        }
                    }
                }
            }

            var pid: pid_t = -1
            if let pidPtr = CFDictionaryGetValue(dict, pidKey) {
                let pidRef = Unmanaged<CFTypeRef>.fromOpaque(pidPtr).takeUnretainedValue()
                if CFGetTypeID(pidRef) == numberTypeID {
                    var rawPid: Int32 = -1
                    if CFNumberGetValue(unsafeBitCast(pidRef, to: CFNumber.self), .sInt32Type, &rawPid) {
                        pid = rawPid
                    }
                }
            }

            var layer = 0
            if let layerPtr = CFDictionaryGetValue(dict, layerKey) {
                let layerRef = Unmanaged<CFTypeRef>.fromOpaque(layerPtr).takeUnretainedValue()
                if CFGetTypeID(layerRef) == numberTypeID {
                    var rawLayer: Int = 0
                    if CFNumberGetValue(unsafeBitCast(layerRef, to: CFNumber.self), .longType, &rawLayer) {
                        layer = rawLayer
                    }
                }
            }

            var ownerName: String?
            if let ownerPtr = CFDictionaryGetValue(dict, ownerKey) {
                if ownerPtr == ownerPtr0 {
                    ownerName = ownerStr0
                } else if ownerPtr == ownerPtr1 {
                    ownerName = ownerStr1
                } else if ownerPtr == ownerPtr2 {
                    ownerName = ownerStr2
                } else if ownerPtr == ownerPtr3 {
                    ownerName = ownerStr3
                } else {
                    let ownerRef = Unmanaged<CFTypeRef>.fromOpaque(ownerPtr).takeUnretainedValue()
                    if CFGetTypeID(ownerRef) == stringTypeID {
                        let bridged = unsafeBitCast(ownerRef, to: CFString.self) as String
                        ownerPtr3 = ownerPtr2; ownerStr3 = ownerStr2
                        ownerPtr2 = ownerPtr1; ownerStr2 = ownerStr1
                        ownerPtr1 = ownerPtr0; ownerStr1 = ownerStr0
                        ownerPtr0 = ownerPtr; ownerStr0 = bridged
                        ownerName = bridged
                    }
                }
            }

            var onScreen = false
            if let screenPtr = CFDictionaryGetValue(dict, onScreenKey) {
                let screenRef = Unmanaged<CFTypeRef>.fromOpaque(screenPtr).takeUnretainedValue()
                let typeID = CFGetTypeID(screenRef)
                if typeID == boolTypeID {
                    onScreen = CFBooleanGetValue(unsafeBitCast(screenRef, to: CFBoolean.self))
                } else if typeID == numberTypeID {
                    var rawBool: Int32 = 0
                    if CFNumberGetValue(unsafeBitCast(screenRef, to: CFNumber.self), .sInt32Type, &rawBool) {
                        onScreen = rawBool != 0
                    }
                }
            }

            snapshots.append(
                CGWindowSnapshot(
                    id: WindowId(bitPattern: idValue),
                    pid: pid,
                    layer: layer,
                    ownerName: ownerName,
                    bounds: bounds,
                    onScreen: onScreen
                )
            )
        }
        return snapshots
    }
}
