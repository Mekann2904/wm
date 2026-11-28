public struct BarContext {
    public let settings: PluginSettings

    public init(settings: PluginSettings) {
        self.settings = settings
    }
}

public protocol BarPlugin: AnyObject {
    init(context: BarContext)
    func start()
    func stop()
    func makeItem(for slot: BarSlot) -> (any BarItem)?
}
