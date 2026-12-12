import Foundation
import WmCore

final class PluginChords {
    struct Entry {
        let owner: String
        let spec: PluginChordSpec
    }

    private var entries: [Chord: Entry] = [:]

    func entry(for chord: Chord) -> Entry? {
        entries[chord]
    }

    @discardableResult func add(_ spec: PluginChordSpec, owner: String) -> Bool {
        let chord = Chord(modifiers: spec.modifiers, keyCode: spec.keyCode)
        let text = chord.text
        if chord.keyCode == KeyNames.eisuKeyCode {
            refusePluginRegistration(
                "plugin \(owner): chord \(text) refused: the eisu key (code 102) is a hold key, not a chord"
            )
            return false
        }
        if let first = entries[chord] {
            refusePluginRegistration(
                "plugin \(owner): chord \(text) refused: plugin \(first.owner) registered it first "
                + "(\(commandText(first.spec.request)))"
            )
            return false
        }
        entries[chord] = Entry(owner: owner, spec: spec)
        return true
    }

    /// Ends every chord `owner` registered; true when one was.
    @discardableResult func remove(owner: String) -> Bool {
        let before = entries.count
        entries = entries.filter { $0.value.owner != owner }
        return entries.count != before
    }

    func request(keyCode: UInt16, modifiers: ChordModifiers) -> Ipc.Request? {
        guard let entry = entries[Chord(modifiers: modifiers, keyCode: keyCode)],
            entry.spec.isEnabled()
        else { return nil }
        return entry.spec.request
    }

    private func commandText(_ request: Ipc.Request) -> String {
        ([request.command] + request.args).joined(separator: " ")
    }
}
