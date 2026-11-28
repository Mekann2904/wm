import Foundation
func refusePluginRegistration(_ message: String) {
    Trace.log(message)
    FileHandle.standardError.write(Data("[mac-overflow-overview] \(message)\n".utf8))
}

protocol InputExtensionClaiming: AnyObject {
    func claim(inputExtension: any InputExtension) -> Bool
}

final class PluginCommands {
    let reserved = Set(Ipc.coreCommandNames)
    private var entries: [String: (spec: PluginCommandSpec, owner: String)] = [:]

    @discardableResult func add(_ command: PluginCommandSpec, owner: String) -> Bool {
        guard let rule = refusal(of: command.name, owner: owner, taken: entries[command.name] != nil) else {
            entries[command.name] = (command, owner)
            return true
        }
        refusePluginRegistration("plugin \(owner): command \"\(command.usage)\" refused: \(rule)")
        return false
    }

    func command(named name: String) -> (spec: PluginCommandSpec, owner: String)? {
        entries[name]
    }

    var names: Set<String> {
        Set(entries.keys)
    }

    private func refusal(of name: String, owner: String, taken: Bool) -> String? {
        if reserved.contains(name) {
            return "\(name) is a core command name"
        }
        let parts = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return "a command name is <plugin>:<verb>"
        }
        guard parts[0] == owner else {
            return "a command name starts with the plugin's own name"
        }
        guard !parts[1].isEmpty else {
            return "a command name has a verb after the colon"
        }
        guard parts[1].range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else {
            return "a verb is lowercase letters, digits and hyphens"
        }
        guard !taken else {
            return "the command name is declared twice"
        }
        return nil
    }
}

extension Engine: PluginHost {
    public var monitors: [MonitorInfo] { store.monitors }

    public var records: [WindowId: WindowRecord] { catalog.records }

    public var floatingWindowIDs: Set<WindowId> {
        get { catalog.floatingWindowIDs }
        set { catalog.floatingWindowIDs = newValue }
    }

    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        store.workspaces(for: monitor)
    }

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        store.activeWorkspace(for: monitor)
    }

    public func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        guard layoutExtension == nil else {
            let line = "[mac-overflow-overview] \(type(of: entry)) cannot claim the layout extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        layoutExtension = entry
        return true
    }

    public func claim(inputExtension entry: any InputExtension) -> Bool {
        input?.claim(inputExtension: entry) ?? false
    }

    @discardableResult func add(command: PluginCommandSpec, owner: String) -> Bool {
        commands.add(command, owner: owner)
    }

    func serving<T>(_ owner: String, _ body: () throws -> T) rethrows -> T {
        let previous = pluginBeingServed
        pluginBeingServed = owner
        defer { pluginBeingServed = previous }
        return try body()
    }

    @discardableResult public func add(chord: PluginChordSpec) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "chord \(KeyBindings.text(Chord(modifiers: chord.modifiers, keyCode: chord.keyCode))) refused: "
                    + "a plugin registers its chords while it is constructed"
            )
            return false
        }
        return chords.add(chord, owner: owner)
    }

    public func parkFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner? = nil
    ) -> Box {
        parker.parkedFrame(
            windowSize: windowSize,
            monitor: monitor,
            corner: corner ?? ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        )
    }

    public func noteWallpaperApplied(_ url: URL) {
        backgroundChanged.send(url)
    }
}
