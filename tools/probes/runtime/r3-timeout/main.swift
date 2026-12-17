import Foundation

final class Outcome {
    let done = DispatchSemaphore(value: 0)
    var count: ssize_t = 0
    var error: Int32 = 0

    func record(_ count: ssize_t, _ error: Int32) {
        self.count = count
        self.error = error
        done.signal()
    }
}

func readOfAnEmptySocket(timeout: Double, productConstruction: Bool) {
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { print("socketpair failed"); exit(1) }
    defer { close(pair[0]); close(pair[1]) }
    var requested = productConstruction
        ? timeval(tv_sec: Int(timeout), tv_usec: 0)
        : timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - Double(Int(timeout))) * 1_000_000))
    _ = setsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &requested, socklen_t(MemoryLayout<timeval>.size))
    var installed = timeval()
    var length = socklen_t(MemoryLayout<timeval>.size)
    _ = getsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &installed, &length)
    let outcome = Outcome()
    let reader = Thread {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(pair[0], &buffer, buffer.count)
        outcome.record(count, errno)
    }
    let started = Date()
    reader.start()
    let returned = outcome.done.wait(timeout: .now() + 3.25) == .success
    let elapsed = (Date().timeIntervalSince(started) * 1000).rounded()
    let ending = returned
        ? "read() returned \(outcome.count) errno \(outcome.error) (\(outcome.error == EAGAIN ? "EAGAIN" : String(cString: strerror(outcome.error)))) after \(elapsed) ms"
        : "read() had not returned \(elapsed) ms later"
    print(String(format: "timeout %.1f s sent as timeval{%d, %d}, the socket now carries {%d, %d}: %@",
        timeout, requested.tv_sec, requested.tv_usec, installed.tv_sec, installed.tv_usec, ending))
}

readOfAnEmptySocket(timeout: 0.5, productConstruction: true)
readOfAnEmptySocket(timeout: 0.5, productConstruction: false)
readOfAnEmptySocket(timeout: 1.5, productConstruction: true)
readOfAnEmptySocket(timeout: 2, productConstruction: true)
