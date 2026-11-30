import Foundation

/// A plugin's own persisted state: one JSON file in its state directory,
/// read whole and replaced atomically, so a plugin owns what it remembers
/// between runs the way `StatePersistence` owns the workspaces.
public struct PluginState {
    public let fileURL: URL

    /// `directory` is `PluginContext.stateDirectory`; it is created on the first write.
    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("state.json")
    }

    /// The saved value; nil when nothing was saved or the file does not decode
    /// as `Value` (a plugin that changes its record starts over).
    public func read<Value: Decodable>(_ type: Value.Type) -> Value? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    @discardableResult public func write<Value: Encodable>(_ value: Value) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
