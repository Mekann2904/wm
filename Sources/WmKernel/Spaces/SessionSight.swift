import CoreGraphics
import Foundation

package enum SessionSight {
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
}
