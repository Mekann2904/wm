import WmCore

public final class Feature: WmPlugin, BarPlugin {
    private let feedback = FixtureDropFeedback()
    private let overview = FixtureOverview()
    private weak var host: (any PluginHost)?

    public init(context: PluginContext) {
        host = context.host
        _ = context.host.claim(transitionExtension: FixtureTransitions())
        overview.claim(context.host)
    }

    init() {}

    public static let commands: [PluginCommandSpec] = [
        Feature.make("fixture:ping", on: Feature.self) { _, _ in .success("pong") }
    ]

    public func start() {
        if let host { feedback.observe(host) }
    }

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
