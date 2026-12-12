struct Invocation: Equatable {
    let configPath: String
    let arguments: [String]

    /// `--config PATH` is read at the front, once: the first two arguments. A `--config`
    /// anywhere else, a second one, or one without a path is refused (nil), and the caller
    /// prints the usage and exits 2. `defaultConfigPath` is the configuration without it.
    static func parse(_ arguments: [String], defaultConfigPath: String) -> Invocation? {
        var rest = Array(arguments)
        var configPath = defaultConfigPath
        if rest.first == "--config" {
            guard rest.count > 1 else { return nil }
            configPath = rest[1]
            rest = Array(rest.dropFirst(2))
        }
        guard !rest.contains("--config") else { return nil }
        return Invocation(configPath: configPath, arguments: rest)
    }
}
