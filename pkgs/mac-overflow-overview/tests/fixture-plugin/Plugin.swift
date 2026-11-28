import OverflowKit

public final class Feature: OverflowPlugin, BarPlugin {
    public init(context: PluginContext) {}

    init() {}

    public static let commands: [PluginCommandSpec] = [
        Feature.make("fixture:ping", on: Feature.self) { _, _ in .success("pong") }
    ]

    public func start() {}

    public func stop() {}
}

extension Feature {
    public convenience init(context: BarContext) {
        self.init()
    }

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        nil
    }
}
