import Foundation
import WmCore

extension Ipc {
    public static var socketPath: String {
        let support = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview"
        return support + "/ipc.sock"
    }

    public static func ensureDirectory() {
        try? FileManager.default.createDirectory(
            atPath: (socketPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
    }

    private static func configureWrites(_ fd: Int32) {
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static let sessionReadTimeoutSeconds = 60

    private static let maxRequestBytes = 1 << 20

    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    private final class Connection {
        let fd: Int32
        private let writeLock = NSLock()
        private var writeFailed = false

        init(fd: Int32) {
            self.fd = fd
            Ipc.configureWrites(fd)
            var timeout = timeval(tv_sec: Ipc.sessionReadTimeoutSeconds, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }

        deinit { close(fd) }

        func respond(_ response: Response) {
            guard var data = try? JSONEncoder().encode(response) else { return }
            data.append(UInt8(ascii: "\n"))
            writeLock.lock()
            defer { writeLock.unlock() }
            guard !writeFailed else { return }
            if !Ipc.writeAll(data, to: fd) { writeFailed = true }
        }
    }

    public final class Server {
        private let stateLock = NSLock()
        private var listeningFD: Int32 = -1
        private var generation = 0
        private let queue = DispatchQueue(label: "wm.ipc")
        private let clientQueue = DispatchQueue(
            label: "wm.ipc.clients",
            qos: .utility,
            attributes: .concurrent
        )
        private let handler: (Request, @escaping (Response) -> Void) -> Void

        public init(handler: @escaping (Request, @escaping (Response) -> Void) -> Void) {
            self.handler = handler
        }

        public func start() -> Bool {
            Ipc.ensureDirectory()
            let path = Ipc.socketPath
            unlink(path)

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }

            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            path.withCString { cString in
                withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                    let length = min(strlen(cString), buffer.count - 1)
                    buffer.baseAddress!.copyMemory(from: cString, byteCount: length)
                }
            }
            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0, listen(fd, 8) == 0 else {
                close(fd)
                return false
            }
            stateLock.lock()
            listeningFD = fd
            generation += 1
            let started = generation
            stateLock.unlock()
            acceptLoop(fd: fd, generation: started)
            return true
        }

        /// The listening socket is shut down here, which ends the accept in flight, and closed
        /// on the accept's own queue once it has: a start that follows before then listens on a
        /// socket of its own, and the loop of the old one ends on its generation.
        public func stop() {
            stateLock.lock()
            let fd = listeningFD
            listeningFD = -1
            generation += 1
            stateLock.unlock()
            guard fd >= 0 else { return }
            shutdown(fd, SHUT_RDWR)
            queue.async { close(fd) }
            unlink(Ipc.socketPath)
        }

        private func isListening(_ fd: Int32, generation started: Int) -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return listeningFD == fd && generation == started
        }

        private func acceptLoop(fd: Int32, generation started: Int) {
            queue.async { [weak self] in
                guard let self, self.isListening(fd, generation: started) else { return }
                let client = accept(fd, nil, nil)
                if client >= 0 {
                    self.clientQueue.async { [weak self] in
                        guard let self else { close(client); return }
                        self.serve(client: client)
                    }
                    self.acceptLoop(fd: fd, generation: started)
                } else if self.isListening(fd, generation: started) {
                    // Out of descriptors, for now: a tight loop would only spin until one frees.
                    self.queue.asyncAfter(deadline: .now() + 0.05) {
                        self.acceptLoop(fd: fd, generation: started)
                    }
                }
            }
        }

        package func serve(client: Int32) {
            let connection = Connection(fd: client)
            defer { withExtendedLifetime(connection) {} }
            var buffer = Data()
            var readBuffer = [UInt8](repeating: 0, count: 4096)

            while true {
                let count = read(client, &readBuffer, readBuffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                buffer.append(contentsOf: readBuffer[0..<count])

                if buffer.count > Ipc.maxRequestBytes {
                    connection.respond(.failure("request line exceeds \(Ipc.maxRequestBytes) bytes"))
                    break
                }

                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = buffer[..<newline]
                    buffer = Data(buffer[buffer.index(after: newline)...])

                    guard
                        let request = try? JSONDecoder().decode(Request.self, from: Data(lineData))
                    else {
                        connection.respond(.failure("malformed request line"))
                        continue
                    }
                    Trace.log("ipc \(request.command) \(request.args.joined(separator: " "))")

                    self.handler(request) { response in
                        connection.respond(response)
                    }
                }
            }
        }
    }

    public static func send(_ request: Request, timeout: Double = 2.0) throws -> Response {
        // A timeval of zero is no timeout at all (Dec 18): a caller that names one refuses it by
        // name instead of waiting on a socket that does not answer.
        var timeoutTimeval = try Ipc.timeoutInterval(for: timeout)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "ipc", code: 1, userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }
        defer { close(fd) }
        configureWrites(fd)

        let path = socketPath
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        path.withCString { cString in
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                let length = min(strlen(cString), buffer.count - 1)
                buffer.baseAddress!.copyMemory(from: cString, byteCount: length)
            }
        }

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw NSError(
                domain: "ipc",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "cannot connect to \(path) — is the daemon running? (wm daemon)"
                ]
            )
        }

        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutTimeval, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeoutTimeval, socklen_t(MemoryLayout<timeval>.size))

        guard let data = try? JSONEncoder().encode(request) else {
            throw NSError(domain: "ipc", code: 6, userInfo: [NSLocalizedDescriptionKey: "could not encode the request"])
        }
        var payload = data
        payload.append(UInt8(ascii: "\n"))
        guard writeAll(payload, to: fd) else {
            throw NSError(domain: "ipc", code: 4, userInfo: [NSLocalizedDescriptionKey: "could not send request to daemon"])
        }

        var buffer = Data()
        var readBuffer = [UInt8](repeating: 0, count: 4096)
        var timedOut = false
        while true {
            let count = read(fd, &readBuffer, readBuffer.count)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { timedOut = true }
            guard count > 0 else { break }
            buffer.append(contentsOf: readBuffer[0..<count])
            if buffer.contains(UInt8(ascii: "\n")) { break }
        }

        guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else {
            throw NSError(
                domain: "ipc",
                code: timedOut ? 5 : 3,
                userInfo: [
                    NSLocalizedDescriptionKey: timedOut
                        ? "timed out waiting for the daemon's response (is it busy?)"
                        : "daemon closed the connection without a response"
                ]
            )
        }
        return try JSONDecoder().decode(Response.self, from: buffer[..<newline])
    }

    /// The timeout as the socket options take it, in whole microseconds (Dec 19): one below a
    /// microsecond rounds up to one, a timeval of zero being no timeout at all, and one past
    /// Int.max microseconds is refused by name, since its seconds do not convert.
    package static func timeoutInterval(for timeout: Double) throws -> timeval {
        guard timeout > 0, timeout.isFinite else {
            throw NSError(
                domain: "ipc", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "the timeout must be above zero seconds (got \(timeout))"]
            )
        }
        let seconds = timeout.rounded(.down)
        guard seconds < Double(Int.max) else {
            throw NSError(
                domain: "ipc", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "the timeout does not fit whole microseconds (got \(timeout))"]
            )
        }
        var tv_sec = Int(seconds)
        var tv_usec = Int32(((timeout - seconds) * 1_000_000).rounded(.up))
        if tv_usec == 1_000_000 {
            tv_sec += 1
            tv_usec = 0
        }
        return timeval(tv_sec: tv_sec, tv_usec: tv_usec)
    }
}
