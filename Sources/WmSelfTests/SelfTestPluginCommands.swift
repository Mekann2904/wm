import Foundation
import WmCore
import WmKernel
import WmRuntime

final class TabsCommandFixture: WmPlugin {
    static let ping = TabsCommandFixture.make("tabs:ping", on: TabsCommandFixture.self) { _, _ in .success("pong") }
    static let toggle = TabsCommandFixture.make("tabs:toggle", on: TabsCommandFixture.self) { _, _ in .success() }
    static let commands: [PluginCommandSpec] = [ping, toggle]

    init(context: PluginContext) {}

    func start() {}
}

/// A plugin that declares the `panel` command the way the Panel plugin does.
final class PanelCommandFixture: WmPlugin {
    init(context: PluginContext) {}

    func start() {}

    static let commands: [PluginCommandSpec] = [
        PluginCommandSpec(usage: "panel <toggle|on|off|next|prev>", arguments: .oneWord(missing: "toggle")) { _, _ in
            .success()
        }
    ]
}

/// A plugin whose `panel` command writes down the words it ran with.
final class PluginWordsFixture: WmPlugin {
    private(set) var received: [[String]] = []

    static let commands = [
        PluginCommandSpec(usage: "panel <toggle|on|off|next|prev>", arguments: .oneWord(missing: "toggle")) { plugin, words in
            (plugin as? PluginWordsFixture)?.received.append(words)
            return .success()
        }
    ]

    init(context: PluginContext) {}

    func start() {}
}

final class WallpaperCommandFixture: WmPlugin {
    static let toggle = WallpaperCommandFixture.make("wallpaper:toggle", on: WallpaperCommandFixture.self) { _, _ in .success() }
    static let commands: [PluginCommandSpec] = [toggle]

    init(context: PluginContext) {}

    func start() {}
}

final class MisnamedCommandFixture: WmPlugin {
    static let core = MisnamedCommandFixture.make("status", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let unprefixed = MisnamedCommandFixture.make("tabs <n>", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let verbless = MisnamedCommandFixture.make("tabs:", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let foreign = MisnamedCommandFixture.make("other:ping <id>", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let uppercased = MisnamedCommandFixture.make("tabs:Toggle", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let underscored = MisnamedCommandFixture.make("tabs:ping_all", on: MisnamedCommandFixture.self) { _, _ in .failure("refused") }
    static let commands: [PluginCommandSpec] = [core, unprefixed, verbless, foreign, uppercased, underscored]

    init(context: PluginContext) {}

    func start() {}
}

enum BarOnlyModule {
    final class Feature: BarPlugin {
        init(context: BarContext) {}

        func start() {}

        func stop() {}

        func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
    }
}

enum BothModule {
    final class Feature: WmPlugin, BarPlugin {
        init(context: PluginContext) {}

        init(context: BarContext) {}

        func start() {}

        func stop() {}

        func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
    }
}

enum DaemonOnlyModule {
    final class Feature: WmPlugin {
        init(context: PluginContext) {}

        func start() {}
    }
}

func capturedStderr(_ body: () -> Void) -> [String] {
    let path = NSTemporaryDirectory() + "self-test-stderr-\(UUID().uuidString).log"
    let descriptor = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
    let saved = dup(STDERR_FILENO)
    dup2(descriptor, STDERR_FILENO)
    body()
    dup2(saved, STDERR_FILENO)
    close(saved)
    close(descriptor)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").map(String.init)
}

extension CommandRegistry {
    /// A registry that accepted each word of `names` as a command of the plugin it names, for
    /// a test that spells a build in one line.
    init(accepting names: [String]) {
        self.init()
        for name in names {
            declare(PluginCommandSpec(usage: name) { _, _ in .success() }, owner: String(name.split(separator: ":")[0]))
        }
    }
}

/// The command parser of a build in which each word of `names` is an accepted plugin command,
/// for a plugin's own self-test, which sees the public interface only.
public func commandParser(accepting names: [String]) -> ([String]) -> Ipc.Request? {
    var registry = CommandRegistry(accepting: names)
    return { registry.parse($0) }
}

private func reportToStderr(_ refusal: CommandRegistry.Refusal) {
    FileHandle.standardError.write(Data("[wm] \(refusal.line)\n".utf8))
}

private func namespaceRefusal(
    _ command: PluginCommandSpec,
    owner: String,
    in registry: inout CommandRegistry
) -> (accepted: Bool, line: String?) {
    var accepted = false
    let lines = capturedStderr { accepted = registry.declare(command, owner: owner, report: reportToStderr) }
    return (accepted, lines.first { $0.contains(command.usage) })
}

extension SelfTest {
    mutating func pluginCommandNamespace() {
        var registry = CommandRegistry()
        let installed = CommandRegistry(accepting: ["tabs:ping", "tabs:toggle", "wallpaper:toggle"])
        let empty = CommandRegistry()
        check(
            CommandRegistry.coreNames == Set(CoreCommand.allCases.map(\.rawValue)) && CoreCommand.allCases.count == 11,
            "the core command names are the eleven core commands, spelled once"
        )
        let core = namespaceRefusal(MisnamedCommandFixture.core, owner: "tabs", in: &registry)
        check(!core.accepted && core.line?.contains("core command name") == true, "status registered by a plugin is refused: a core name")
        let unprefixed = namespaceRefusal(MisnamedCommandFixture.unprefixed, owner: "tabs", in: &registry)
        check(!unprefixed.accepted && unprefixed.line?.contains("<plugin>:<verb>") == true, "tabs without a verb is refused")
        let verbless = namespaceRefusal(MisnamedCommandFixture.verbless, owner: "tabs", in: &registry)
        check(!verbless.accepted && verbless.line?.contains("verb after the colon") == true, "tabs: is refused")
        let foreign = namespaceRefusal(MisnamedCommandFixture.foreign, owner: "tabs", in: &registry)
        check(!foreign.accepted && foreign.line?.contains("plugin's own name") == true, "other:ping for owner tabs is refused")
        let uppercased = namespaceRefusal(MisnamedCommandFixture.uppercased, owner: "tabs", in: &registry)
        check(!uppercased.accepted && uppercased.line?.contains("lowercase letters, digits and hyphens") == true,
              "tabs:Toggle is refused: an uppercase verb")
        let underscored = namespaceRefusal(MisnamedCommandFixture.underscored, owner: "tabs", in: &registry)
        check(!underscored.accepted && underscored.line?.contains("lowercase letters, digits and hyphens") == true,
              "tabs:ping_all is refused: an underscore in the verb")
        check(
            registry.names.isEmpty && registry.refusals.count == 6 && registry.refusals.map(\.owner) == Array(repeating: "tabs", count: 6),
            "a refused command leaves no name behind, and each refusal is kept with its owner"
        )
        check(namespaceRefusal(TabsCommandFixture.ping, owner: "tabs", in: &registry).accepted, "tabs:ping for owner tabs is accepted")
        let twice = namespaceRefusal(TabsCommandFixture.ping, owner: "tabs", in: &registry)
        check(!twice.accepted && twice.line?.contains("declared twice") == true
                && registry.command(named: "tabs:ping")?.spec.usage == "tabs:ping",
              "tabs:ping registered twice: the second is refused and the first stays")
        check(registry.declare(TabsCommandFixture.toggle, owner: "tabs") && registry.declare(WallpaperCommandFixture.toggle, owner: "wallpaper"),
              "tabs:toggle and wallpaper:toggle coexist")
        check(registry.names == ["tabs:ping", "tabs:toggle", "wallpaper:toggle"], "names holds the accepted command of every owner")
        check(registry.command(named: "wallpaper:toggle")?.owner == "wallpaper", "a registered command remembers its owner")
        check(
            empty.parse(["grid"])?.args == [] && empty.parse(["grid", "off", "--monitor", "7"])
                == Ipc.Request(command: "grid", args: ["off", "--monitor", "7"]),
            "grid parses with no argument and passes the arguments it is given"
        )
        check(CommandRegistry.movedNames == ["fullscreen", "measure-corners", "zen", "overview", "panel"],
              "the names a core feature moved out of the daemon keeps are fullscreen, measure-corners, zen, overview and panel")
        var moved = CommandRegistry()
        check(moved.declare(PluginCommandSpec(usage: "measure-corners") { _, _ in .success() }, owner: "active-border"),
              "a moved core name is accepted without the plugin's prefix")
        let secondMoved = capturedStderr {
            _ = moved.declare(
                PluginCommandSpec(usage: "measure-corners") { _, _ in .success() }, owner: "wallpaper", report: reportToStderr
            )
        }
        check(
            !moved.declare(PluginCommandSpec(usage: "measure-corners") { _, _ in .success() }, owner: "zen")
                && secondMoved.first?.contains("declared twice") == true
                && moved.command(named: "measure-corners")?.owner == "active-border"
                && moved.refusals.map(\.owner) == ["wallpaper", "zen"],
            "the second and the third owner of a moved core name are refused, and the first stays"
        )
        check(CommandRegistry.coreNames.allSatisfy { empty.parse([$0])?.command == $0 },
              "every core command name parses through an empty registry")
        check(["toggle", "ping", "wallpaper", "caps-overlay"].allSatisfy { empty.parse([$0]) == nil },
              "no other unprefixed name does: toggle, ping, wallpaper, caps-overlay")
        check(installed.parse(["wallpaper:toggle"])?.command == "wallpaper:toggle"
                && CommandRegistry(accepting: ["tabs:ping"]).parse(["wallpaper:toggle"]) == nil,
              "wallpaper:toggle parses only when a plugin of the build declares it")
        check(foreign.line?.hasPrefix(#"[wm] plugin tabs: command "other:ping <id>" refused: "#) == true,
              "the refusal line names owner, usage and rule")
        check(
            empty.parse(["status", "extra"]) == nil && empty.refusal(for: ["status", "extra"]) == "takes no argument"
                && empty.parse(["panel", "on"]) == nil && empty.refusal(for: ["panel", "on"]) == "is an unknown command"
                && installed.parse(["tabs:ping", "a", "b"])?.args == ["a", "b"],
            "a core command that takes no word refuses one, a build without the panel plugin knows no panel command, a plugin command keeps its words"
        )
        var withPanel = CommandRegistry()
        for spec in PanelCommandFixture.commands {
            withPanel.declare(spec, owner: "panel")
        }
        check(
            withPanel.parse(["panel"])?.args == ["toggle"] && withPanel.parse(["panel", "next"])?.args == ["next"]
                && withPanel.parse(["panel", "on", "off"]) == nil
                && withPanel.refusal(for: ["panel", "on", "off"]) == "takes one argument"
                && withPanel.usageLines(bar: false).contains("panel <toggle|on|off|next|prev>"),
            "the panel command of a build that links it takes at most one word, reads toggle when none, and is listed"
        )
        withPanel.declare(PluginCommandSpec(usage: "panel:close", arguments: .noWords) { _, _ in .success() }, owner: "panel")
        check(
            withPanel.parse(["panel:close"])?.args == [] && withPanel.refusal(for: ["panel:close", "now"]) == "takes no argument",
            "a plugin command that takes no word refuses one before the daemon sees it"
        )
        check(
            empty.refusal(for: []) == "spells no command" && empty.refusal(for: ["bogus"]) == "is an unknown command"
                && empty.refusal(for: ["focus", "left"]) == nil
                && registry.isKnown("status") && registry.isKnown("tabs:ping")
                && !registry.isKnown("bogus") && !registry.isKnown("tabs"),
            "refusal says why a line is no command of this build, and isKnown agrees with it"
        )
        let lines = installed.usageLines(bar: true)
        check(
            lines.first == "usage: wm [--config PATH] [daemon | bar | check-config | <command> ...]"
                && Array(lines.dropFirst().prefix(11)) == CoreCommand.allCases.map(\.usage)
                && Array(lines.suffix(3)) == ["tabs:ping", "tabs:toggle", "wallpaper:toggle"]
                && empty.usageLines(bar: false).first == "usage: wm [--config PATH] [daemon | check-config | <command> ...]",
            "usage names bar only when the build has one, then lists the core commands in their declared order and the plugin commands in link order"
        )
    }

    mutating func daemonPluginHalves() {
        let entries: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
            (name: "solo", daemon: nil, bar: BarOnlyModule.Feature.self),
            (name: "both", daemon: BothModule.Feature.self, bar: BothModule.Feature.self),
            (name: "daemon", daemon: DaemonOnlyModule.Feature.self, bar: nil),
        ]
        daemonHandsAPluginTheWordsOfItsRule()
        let halves = DaemonMain.halves(entries)
        check(
            halves.daemon.map(\.name) == ["both", "daemon"] && halves.names == ["solo", "both", "daemon"],
            "the daemon constructs only the entries with a daemon half and claims every entry's name, a bar-only one included"
        )
        check(
            halves.daemon.first.map { ObjectIdentifier($0.type) } == ObjectIdentifier(BothModule.Feature.self)
                && entries.filter { $0.bar != nil }.map(\.name) == ["solo", "both"],
            "an entry that declares both protocols supplies a daemon type and a bar type"
        )
    }

    /// The daemon hands a plugin's command the words of its rule, because a socket client or a
    /// chord reaches it without the command line's parser: a request that leaves out the word of
    /// a command that takes at most one carries the rule's word, and one that breaks the rule is
    /// refused before the plugin runs.
    mutating func daemonHandsAPluginTheWordsOfItsRule() {
        let monitor = Self.isolatedDisplay(949, x: 115_000)
        let daemon = Self.isolatedDaemon(
            load: ConfigLoad(), configPath: "", plugins: [("panel", PluginWordsFixture.self, nil)], monitors: [monitor]
        )
        guard let plugin = daemon.plugins.first?.plugin as? PluginWordsFixture else {
            return check(false, "the daemon builds the plugin")
        }
        var answer: Ipc.Response?
        daemon.handlerBox.handler?(Ipc.Request(command: "panel", args: [])) { response in
            DispatchQueue.main.async { answer = response }
        }
        SelfTest.pumpRunLoop(until: { answer != nil })
        check(
            plugin.received == [["toggle"]] && answer?.ok == true,
            "a socket request with no word reaches the plugin as toggle (\(plugin.received), \(String(describing: answer)))"
        )
        let chord = daemon.perform(Ipc.Request(command: "panel", args: []))
        let word = daemon.perform(Ipc.Request(command: "panel", args: ["next"]))
        check(
            plugin.received == [["toggle"], ["toggle"], ["next"]] && chord.ok && word.ok,
            "a chord's request with no word carries toggle as well, and a word passes as it is (\(plugin.received))"
        )
        let refused = daemon.perform(Ipc.Request(command: "panel", args: ["on", "off"]))
        check(
            plugin.received.count == 3 && refused.ok == false && refused.error == "panel takes one argument",
            "a request with a second word is refused before the plugin runs (\(String(describing: refused.error)))"
        )
    }
}
