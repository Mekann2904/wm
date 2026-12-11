import WmCore

public final class Feature: WmPlugin, BarPlugin {
    private let feedback = FixtureDropFeedback()
    private let overview = FixtureOverview()
    public let layout = FixtureLayout()
    public let input = FixtureInput()
    private weak var host: (any PluginHost)?

    public init(context: PluginContext) {
        host = context.host
        _ = context.host.claim(transitionExtension: FixtureTransitions())
        _ = context.host.claim(layoutExtension: layout)
        _ = context.host.claim(inputExtension: input)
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
