import Foundation

package enum WineProcess {
    case steam, game, other

    package static func identify(_ path: String) -> WineProcess {
        let path = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        if path.contains("/steamapps/common/") && path.hasSuffix(".exe") { return .game }
        switch path.split(separator: "/").last {
        case "steam.exe", "steamwebhelper.exe", "steamwebhelper.bridge-real.exe":
            return .steam
        default:
            return .other
        }
    }

    // Wine 11 runs the loader as "wine" and places the Windows executable in argv[0].
    static func read(_ pid: pid_t) -> WineProcess {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return .other }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &buffer, &size, nil, 0) == 0 else { return .other }
        let strings = buffer.prefix(size).dropFirst(MemoryLayout<Int32>.size)
        guard let end = strings.firstIndex(of: 0) else { return .other }
        let arguments = strings[end...].drop(while: { $0 == 0 })
        guard let terminator = arguments.firstIndex(of: 0) else { return .other }
        return identify(String(decoding: arguments[..<terminator], as: UTF8.self))
    }
}
