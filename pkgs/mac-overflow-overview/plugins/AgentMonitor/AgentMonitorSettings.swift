import OverflowKit

struct AgentMonitorSettings {
    let remoteHosts: [String]

    init(_ settings: PluginSettings) {
        remoteHosts = Self.validated(settings.stringArray("remote-hosts", default: []), settings)
    }

    private static func validated(_ hosts: [String], _ settings: PluginSettings) -> [String] {
        guard let host = hosts.first(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) else {
            return hosts
        }
        settings.fail(
            "remote-hosts",
            "holds `\(host)`, which is empty or has whitespace; the key keeps its default"
        )
        return []
    }
}
