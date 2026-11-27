import Darwin
import Foundation

enum NativeSpaceSession {
    static let current: String? = read()

    private static func read() -> String? {
        var boot = [CChar](repeating: 0, count: 128)
        var size = boot.count
        guard sysctlbyname("kern.bootsessionuuid", &boot, &size, nil, 0) == 0,
            let bootID = UUID(uuidString: String(cString: boot))?.uuidString else { return nil }
        let capacity = max(Int(proc_listallpids(nil, 0)) * 2, 256)
        var pids = [Int32](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return nil }
        var candidates: [String] = []
        for pid in pids.prefix(min(Int(count), capacity)) where pid > 0 {
            let pathSize = 4 * Int(MAXPATHLEN)
            var path = [CChar](repeating: 0, count: pathSize)
            guard proc_pidpath(pid, &path, UInt32(pathSize)) > 0 else { continue }
            let executable = String(cString: path)
            guard executable.hasPrefix("/System/Library/"), executable.hasSuffix("/WindowServer") else { continue }
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var length = MemoryLayout<kinfo_proc>.size
            guard sysctl(&mib, 4, &info, &length, nil, 0) == 0,
                length == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { continue }
            let started = info.kp_proc.p_un.__p_starttime
            guard started.tv_sec > 0 else { continue }
            candidates.append("\(bootID):\(pid):\(started.tv_sec):\(started.tv_usec)")
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}
