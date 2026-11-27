public enum App {
    public static func runDaemon(
        configPath: String,
        lockPath: String,
        plugins: [(name: String, type: any OverflowPlugin.Type)]
    ) {
        DaemonMain.run(configPath: configPath, lockPath: lockPath, plugins: plugins)
    }

    public static func runBar(configPath: String) {
        BarMain.run(configPath: configPath)
    }

    public static func runBench() -> Int32 {
        Bench.run()
    }
}
