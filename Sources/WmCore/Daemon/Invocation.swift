struct Invocation: Equatable {
    let configPath: String
    let arguments: [String]

    static func parse(_ arguments: [String], defaultConfigPath: String) -> Invocation? {
        guard arguments.first == "--config" else {
            return Invocation(configPath: defaultConfigPath, arguments: arguments)
        }
        guard arguments.count > 1 else { return nil }
        return Invocation(configPath: arguments[1], arguments: Array(arguments.dropFirst(2)))
    }
}
