import Foundation

final class KeyMap {
    private var user: [Chord: Ipc.Request?]
    private let plugins: PluginChords

    init(user: [Chord: Ipc.Request?] = [:], plugins: PluginChords) {
        self.user = user
        self.plugins = plugins
    }

    func request(keyCode: UInt16, modifiers: ChordModifiers) -> Ipc.Request? {
        let chord = Chord(modifiers: modifiers, keyCode: keyCode)
        if let bound = user[chord] { return bound }
        if let request = plugins.request(keyCode: keyCode, modifiers: modifiers) { return request }
        return KeyBindings.default[chord]
    }
}
