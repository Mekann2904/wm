#if canImport(Darwin)
import Darwin
#endif
import Foundation

package enum SingleInstance {
    package static func becomePrimaryIfFree(lockPath: String) -> Bool {
        let parent = (lockPath as NSString).deletingLastPathComponent
        mkdir(parent, 0o700)
        let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            FileHandle.standardError.write(
                "[wm] cannot open single-instance lock \(lockPath): \(String(cString: strerror(errno)))\n".data(using: .utf8)!
            )
            return false
        }

        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            var pid = getpid()
            _ = withUnsafeBytes(of: &pid) { buffer in
                pwrite(fd, buffer.baseAddress, buffer.count, 0)
            }
            return true
        }

        for _ in 0..<40 {
            usleep(50_000)
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                var pid = getpid()
                _ = withUnsafeBytes(of: &pid) { buffer in
                    pwrite(fd, buffer.baseAddress, buffer.count, 0)
                }
                return true
            }
        }

        if getppid() == 1 {
            var holder: pid_t = 0
            _ = withUnsafeMutableBytes(of: &holder) { buffer in
                pread(fd, buffer.baseAddress, buffer.count, 0)
            }
            if holder != 0, holder != getpid(), Self.holderRunsOwnExecutable(holder) {
                kill(holder, SIGTERM)
            }
            for _ in 0..<30 {
                usleep(100_000)
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    var pid = getpid()
                    _ = withUnsafeBytes(of: &pid) { buffer in
                        pwrite(fd, buffer.baseAddress, buffer.count, 0)
                    }
                    return true
                }
            }
        }
        close(fd)
        return false
    }

    private static func holderRunsOwnExecutable(_ pid: pid_t) -> Bool {
        var holderPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(Int32(pid), &holderPath, UInt32(holderPath.count)) > 0 else {
            return false
        }
        var ownPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(Int32(getpid()), &ownPath, UInt32(ownPath.count)) > 0 else {
            return false
        }
        return strcmp(holderPath, ownPath) == 0
    }
}
