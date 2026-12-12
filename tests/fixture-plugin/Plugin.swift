import WmCore

public final class Feature: WmPlugin, BarPlugin {
    /// One entry of the fixture's table `[plugin.fixture.pet.<n>]`.
    public struct Pet: Equatable {
        public let name: String
        public let kind: String
    }

    private let feedback = FixtureDropFeedback()
    /// The fixture's table, in file order: what a plugin reads with `tables(under:)`.
    public private(set) var pets: [Pet] = []
    private let overview = FixtureOverview()
    public let layout = FixtureLayout()
    public let input = FixtureInput()
    private weak var host: (any PluginHost)?

    public init(context: PluginContext) {
        host = context.host
        pets = Self.readPets(context.settings)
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

    public func reload(context: PluginContext) {
        pets = Self.readPets(context.settings)
    }

    static func readPets(_ settings: PluginSettings) -> [Pet] {
        settings.tables(under: "pet").map { table in
            Pet(name: table.string("name", default: ""), kind: table.string("kind", default: "cat"))
        }
    }
}

extension Feature {
    public convenience init(context: BarContext) {
        self.init()
    }

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        nil
    }
}
