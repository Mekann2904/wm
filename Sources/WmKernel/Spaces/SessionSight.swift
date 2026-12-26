import CoreGraphics
import Foundation

package enum SessionSight {
    private static let lockedKey: CFString = "CGSSessionScreenIsLocked" as CFString
    private static let onConsoleKey: CFString = kCGSessionOnConsoleKey as CFString
    private static let numberTypeID = CFNumberGetTypeID()
    private static let boolTypeID = CFBooleanGetTypeID()

    package static func isUnavailable(sessionDictionary: [String: Any]?) -> Bool {
        guard let dict = sessionDictionary else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Int, locked != 0 {
            return true
        }
        if let onConsole = dict[kCGSessionOnConsoleKey as String] as? Int, onConsole == 0 {
            return true
        }
        return false
    }

    /// Reads the two session flags directly from `CFDictionary` without bridging the whole
    /// session dictionary into Swift `[String: Any]`.
    package static func isUnavailable(cfDictionary raw: CFDictionary?) -> Bool {
        guard let raw else { return false }
        let lockedPtr = Unmanaged.passUnretained(lockedKey).toOpaque()
        if let valuePtr = CFDictionaryGetValue(raw, lockedPtr) {
            let ref = Unmanaged<CFTypeRef>.fromOpaque(valuePtr).takeUnretainedValue()
            let typeID = CFGetTypeID(ref)
            if typeID == boolTypeID {
                if CFBooleanGetValue(unsafeBitCast(ref, to: CFBoolean.self)) { return true }
            } else if typeID == numberTypeID {
                var value: Int = 0
                if CFNumberGetValue(unsafeBitCast(ref, to: CFNumber.self), .longType, &value), value != 0 {
                    return true
                }
            }
        }
        let consolePtr = Unmanaged.passUnretained(onConsoleKey).toOpaque()
        if let valuePtr = CFDictionaryGetValue(raw, consolePtr) {
            let ref = Unmanaged<CFTypeRef>.fromOpaque(valuePtr).takeUnretainedValue()
            let typeID = CFGetTypeID(ref)
            if typeID == boolTypeID {
                if !CFBooleanGetValue(unsafeBitCast(ref, to: CFBoolean.self)) { return true }
            } else if typeID == numberTypeID {
                var value: Int = 1
                if CFNumberGetValue(unsafeBitCast(ref, to: CFNumber.self), .longType, &value), value == 0 {
                    return true
                }
            }
        }
        return false
    }
}
