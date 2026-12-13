import Foundation
import WmCore

/// The `[binds]` section: chord text, the user's table, and the issues a bad
/// line raises. Core binds nothing of its own; a shipped chord table is a
/// plugin's policy (`input-profile` carries the stock one).
package enum KeyBindings {
    package struct Resolved {
        package var table: [Chord: Ipc.Request?] = [:]
        package var issues: [ConfigIssue] = []
    }

    package static func parseChord(_ text: String) -> Chord? {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyCode = KeyNames.keyCode(parts[parts.count - 1]) else { return nil }
        var modifiers: ChordModifiers = []
        for part in parts.dropLast() {
            guard let modifier = KeyNames.modifierNames.first(where: { $0.name == part })?.set, !modifiers.contains(modifier) else {
                return nil
            }
            modifiers.insert(modifier)
        }
        return Chord(modifiers: modifiers, keyCode: keyCode)
    }

    package static func resolve(_ binds: [ConfigLoad.BindLine], registry: CommandRegistry) -> Resolved {
        var resolved = Resolved()
        var firstLines: [Chord: Int] = [:]
        for bind in binds {
            let chordText = Config.unquoted(bind.chord) ?? bind.chord
            let command = Config.unquoted(bind.command) ?? bind.command
            func drop(_ message: String) {
                resolved.issues.append(ConfigIssue(line: bind.line, section: "binds", message: message))
            }
            guard let chord = parseChord(chordText) else {
                drop("`\(chordText)` cannot be parsed as a chord (cmd, ctrl, opt and shift joined by + to one key name); "
                    + "the line is skipped")
                continue
            }
            let request: Ipc.Request?
            if command == "none" {
                request = nil
            } else {
                let words = command.split(separator: " ").map(String.init)
                guard let parsed = registry.parse(words) else {
                    drop("`\(command)` \(registry.refusal(for: words) ?? "is an unknown command"); the line is skipped")
                    continue
                }
                request = parsed
            }
            if let first = firstLines[chord] {
                drop("`\(chordText)` is bound twice (first at line \(first)); the last line wins")
            } else {
                firstLines[chord] = bind.line
            }
            resolved.table[chord] = request
        }
        return resolved
    }
}
