/// The IPC between the CLI, the daemon and a plugin: the request and the answer.
/// The socket and the command table extend this name in Ipc.swift.
public enum Ipc {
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
}
