import WmCore

/// The keyboard policy of a stock build: the default chords and the JIS Eisu
/// modal layer. Core only carries the mechanism, so a build without this
/// plugin binds nothing of its own and ordinary macOS shortcuts reach macOS.
public final class Feature: WmPlugin {
    public init(context: PluginContext) {
        ProfileChords.register(on: context.host)
        context.host.add(hold: ProfileHold.makeSpec())
    }

    public func start() {}
}
