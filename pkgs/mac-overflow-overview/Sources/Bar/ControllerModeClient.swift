import Foundation

enum ControllerModeViewState: Equatable {
    case checking
    case cursor
    case steam
    case unavailable

    var title: String {
        switch self {
        case .checking: "Controller mode"
        case .cursor: "Cursor control"
        case .steam: "Steam gamepad"
        case .unavailable: "Controller offline"
        }
    }

    var detail: String {
        switch self {
        case .checking: "Checking companion"
        case .cursor: "Click to pass pad to Steam"
        case .steam: "Click to resume cursor control"
        case .unavailable: "Companion unavailable"
        }
    }

    static func from(modeName: String?) -> Self {
        switch modeName {
        case "desktop": .cursor
        case "game": .steam
        default: .unavailable
        }
    }
}

final class ControllerModeClient {
    private static var socketPath: String {
        NSHomeDirectory() + "/Library/Application Support/mac-controller-companion/control.sock"
    }

    private struct Request: Encodable {
        var command: String
    }

    private struct Response: Decodable {
        var ok: Bool
        var mode: String?
    }

    func status(completion: @escaping (ControllerModeViewState) -> Void) {
        perform(command: "status", completion: completion)
    }

    func toggle(completion: @escaping (ControllerModeViewState) -> Void) {
        perform(command: "toggle", completion: completion)
    }

    private func perform(
        command: String,
        completion: @escaping (ControllerModeViewState) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            let state = Self.request(command: command)
            DispatchQueue.main.async { completion(state) }
        }
    }

    private static func request(command: String) -> ControllerModeViewState {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        socketPath.withCString { cString in
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                let length = min(strlen(cString), buffer.count - 1)
                buffer.baseAddress!.copyMemory(from: cString, byteCount: length)
            }
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0,
            var payload = try? JSONEncoder().encode(Request(command: command))
        else { return .unavailable }
        payload.append(UInt8(ascii: "\n"))
        guard writeAll(payload, to: fd) else { return .unavailable }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while responseData.count < 8192 && !responseData.contains(UInt8(ascii: "\n")) {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return .unavailable }
            responseData.append(contentsOf: chunk[0..<count])
        }
        guard let newline = responseData.firstIndex(of: UInt8(ascii: "\n")),
            let response = try? JSONDecoder().decode(
                Response.self,
                from: Data(responseData[..<newline])
            ),
            response.ok
        else { return .unavailable }
        return .from(modeName: response.mode)
    }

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
}
