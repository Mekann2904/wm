import Foundation

final class Acceptor {
    var serverFD: Int32 = -1
    let queue = DispatchQueue(label: "wm.ipc")
    let done = DispatchSemaphore(value: 0)
    var iterations = 0
    var clients = 0

    func acceptLoop() {
        queue.async { [weak self] in
            guard let self, self.serverFD >= 0 else {
                self?.done.signal()
                return
            }
            let client = accept(self.serverFD, nil, nil)
            self.iterations += 1
            if client >= 0 {
                self.clients += 1
                close(client)
            }
            self.acceptLoop()
        }
    }
}

func cpuMilliseconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
}

let root = CommandLine.arguments[1]
let path = root + "/spin.sock"
unlink(path)
let listener = socket(AF_UNIX, SOCK_STREAM, 0)
var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of: &address.sun_path) { buffer in
    buffer.baseAddress!.copyMemory(from: path, byteCount: min(path.utf8.count, buffer.count - 1))
}
let bound = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard bound == 0, listen(listener, 8) == 0 else { print("listen failed: \(errno)"); exit(1) }
let queued = 8
var callers: [Int32] = []
for _ in 0..<queued {
    let client = socket(AF_UNIX, SOCK_STREAM, 0)
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { print("connect failed: \(errno)"); exit(1) }
    callers.append(client)
}
var limit = rlimit()
getrlimit(RLIMIT_NOFILE, &limit)
var filled: [Int32] = []
while true {
    let descriptor = dup(listener)
    guard descriptor >= 0 else { break }
    filled.append(descriptor)
}
print("\(queued) clients wait in the backlog; \(filled.count) descriptors filled the table up to the soft limit \(limit.rlim_cur)")

let acceptor = Acceptor()
acceptor.serverFD = listener
let cpuBefore = cpuMilliseconds()
let started = Date()
acceptor.acceptLoop()
usleep(300_000)
let wall = Date().timeIntervalSince(started) * 1000
let cpu = cpuMilliseconds() - cpuBefore
print(String(format: "acceptLoop at the ceiling ran %.0f ms: %d accept() calls in total, %d clients served, CPU %.0f ms (%.1f%% of one core)",
    wall, acceptor.iterations, acceptor.clients, cpu, cpu / wall * 100))

for descriptor in filled { close(descriptor) }
for client in callers { close(client) }
let second = Acceptor()
second.serverFD = listener
second.acceptLoop()
usleep(200_000)
let stopped = Date()
if second.serverFD >= 0 {
    shutdown(second.serverFD, SHUT_RDWR)
    close(second.serverFD)
    second.serverFD = -1
}
let returned = second.done.wait(timeout: .now() + 2) == .success
print("stop() while the queue's thread sits in accept(): the thread \(returned ? "returned after \((Date().timeIntervalSince(stopped) * 1000).rounded()) ms" : "is still blocked in accept() 2000 ms later")")
