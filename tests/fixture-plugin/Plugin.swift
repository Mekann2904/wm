import WmCore

public final class Feature: WmPlugin, BarPlugin {
    public init(context: PluginContext) {
        _ = context.host.claim(transitionExtension: FixtureTransitions())
    }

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
