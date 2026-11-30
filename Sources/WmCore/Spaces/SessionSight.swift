import CoreGraphics
import Foundation

enum SessionSight {
    static var blindOverride: Bool?

    static func isUnavailable(sessionDictionary: [String: Any]?) -> Bool {
        guard let dict = sessionDictionary else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Int, locked != 0 {
            return true
        }
        if let onConsole = dict[kCGSessionOnConsoleKey as String] as? Int, onConsole == 0 {
            return true
        }
        return false
    }

    static var blind: Bool {
        if let blindOverride { return blindOverride }
        return isUnavailable(sessionDictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
    }
}
