import OverflowKit

/// The keyboard and pointer policy of a stock build: the 67 default chords, the
/// JIS Eisu modal layer and the Option mouse chords. Core only carries the
/// mechanism, so a build without this plugin binds nothing of its own and
/// ordinary macOS shortcuts reach macOS.
public final class Feature: OverflowPlugin {
    public init(context: PluginContext) {
        ProfileChords.register(on: context.host)
        context.host.add(hold: ProfileHold.makeSpec())
        context.host.add(pointer: ProfilePointer.makeSpec())
    }

    public func start() {}
}
