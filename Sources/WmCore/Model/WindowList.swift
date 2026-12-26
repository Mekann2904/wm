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

        var lastOwnerPtr: UnsafeRawPointer?
        var lastOwnerString: String?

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
                    var rect = CGRect.zero
                    if CGRectMakeWithDictionaryRepresentation(
                        unsafeBitCast(boundsRef, to: CFDictionary.self), &rect
                    ) {
                        bounds = Box(
                            x: rect.origin.x, y: rect.origin.y,
                            width: rect.size.width, height: rect.size.height
                        )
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
                if ownerPtr == lastOwnerPtr {
                    ownerName = lastOwnerString
                } else {
                    let ownerRef = Unmanaged<CFTypeRef>.fromOpaque(ownerPtr).takeUnretainedValue()
                    if CFGetTypeID(ownerRef) == stringTypeID {
                        let bridged = unsafeBitCast(ownerRef, to: CFString.self) as String
                        lastOwnerPtr = ownerPtr
                        lastOwnerString = bridged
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
