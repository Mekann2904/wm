import Foundation

public enum Ipc {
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

    public struct Request: Codable, Equatable {
        public var command: String
        public var args: [String] = []

        public init(command: String, args: [String] = []) {
            self.command = command
            self.args = args
        }
    }

    public struct Response: Codable {
        public var ok: Bool
        public var error: String?
        public var result: String?

        public static func success(_ result: String? = nil) -> Response {
            Response(ok: true, error: nil, result: result)
        }

        public static func failure(_ message: String) -> Response {
            Response(ok: false, error: message, result: nil)
        }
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
        private var serverFD: Int32 = -1
        private let queue = DispatchQueue(label: "mac-overflow-overview.ipc")
        private let clientQueue = DispatchQueue(
            label: "mac-overflow-overview.ipc.clients",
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
            serverFD = fd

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
                serverFD = -1
                return false
            }

            acceptLoop()
            return true
        }

        public func stop() {
            if serverFD >= 0 {
                shutdown(serverFD, SHUT_RDWR)
                close(serverFD)
                serverFD = -1
            }
            unlink(Ipc.socketPath)
        }

        private func acceptLoop() {
            queue.async { [weak self] in
                guard let self, self.serverFD >= 0 else { return }
                let client = accept(self.serverFD, nil, nil)
                if client >= 0 {
                    self.clientQueue.async { [weak self] in
                        guard let self else { close(client); return }
                        self.serve(client: client)
                    }
                }
                self.acceptLoop()
            }
        }

        func serve(client: Int32) {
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
                        "cannot connect to \(path) — is the daemon running? (mac-overflow-overview daemon)"
                ]
            )
        }

        var timeoutTimeval = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutTimeval, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeoutTimeval, socklen_t(MemoryLayout<timeval>.size))

        var payload = Data()
        if let data = try? JSONEncoder().encode(request) {
            payload = data
        }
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

    static let coreCommandNames: Set<String> = [
        "status", "reload-config", "prepare-restart", "close",
        "fullscreen", "panel", "zen", "focus", "workspace", "move", "pan", "columns", "overview",
        "move-node-to-workspace",
    ]

    /// Names the product CLI keeps while a plugin implements them: a core feature
    /// that moved out of the daemon keeps its command name, and one plugin owns it.
    public static let movedCommandNames: Set<String> = [
        "measure-corners",
    ]

    public static func parseArguments(
        _ arguments: [String],
        pluginCommands: Set<String> = []
    ) -> Request? {
        guard let command = arguments.first, !command.isEmpty else { return nil }
        let args = Array(arguments.dropFirst())
        switch command {
        case "status", "reload-config", "prepare-restart", "close":
            return Request(command: command, args: [])
        case "fullscreen":
            return Request(command: command, args: [args.first ?? "toggle"])
        case "panel":
            return Request(command: command, args: [args.first ?? "toggle"])
        case "zen":
            if args.first == "swap", args.count > 1 {
                return Request(command: command, args: args)
            }
            return Request(command: command, args: [args.first ?? "toggle"])
        case "focus", "workspace", "move", "pan", "columns", "overview", "move-node-to-workspace":
            return Request(command: command, args: args)
        default:
            return pluginCommands.contains(command) ? Request(command: command, args: args) : nil
        }
    }
}
