import WmCore

public enum App {
    public static func runDaemon(configPath: String, lockPath: String, plugins: PluginTable) {
        DaemonMain.run(configPath: configPath, lockPath: lockPath, plugins: plugins)
    }
}
