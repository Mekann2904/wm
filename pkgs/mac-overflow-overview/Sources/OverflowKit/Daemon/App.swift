public enum App {
    public static func runDaemon(
        configPath: String,
        lockPath: String,
        plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) {
        DaemonMain.run(configPath: configPath, lockPath: lockPath, plugins: plugins)
    }

    public static func runBar(
        configPath: String,
        plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) {
        BarMain.run(configPath: configPath, plugins: plugins)
    }

    public static func runBench() -> Int32 {
        Bench.run()
    }
}
