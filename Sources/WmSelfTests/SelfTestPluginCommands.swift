@testable import WmCore
import Foundation

final class TabsCommandFixture: WmPlugin {
    static let ping = TabsCommandFixture.make("tabs:ping", on: TabsCommandFixture.self) { _, _ in .success("pong") }
    static let toggle = TabsCommandFixture.make("tabs:toggle", on: TabsCommandFixture.self) { _, _ in .success() }
    static let commands: [PluginCommandSpec] = [ping, toggle]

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

private func namespaceRefusal(
    _ command: PluginCommandSpec,
    owner: String,
    in registry: PluginCommands
) -> (accepted: Bool, line: String?) {
    var accepted = false
    let lines = capturedStderr { accepted = registry.add(command, owner: owner) }
    return (accepted, lines.first { $0.contains(command.usage) })
}

extension SelfTest {
    mutating func pluginCommandNamespace() {
        let registry = PluginCommands()
        let installed = Set((TabsCommandFixture.commands + WallpaperCommandFixture.commands).map(\.name))
        check(registry.reserved == Set(Ipc.coreCommandNames), "a fresh PluginCommands reserves every core command name")
        let core = namespaceRefusal(MisnamedCommandFixture.core, owner: "tabs", in: registry)
        check(!core.accepted && core.line?.contains("core command name") == true, "status registered by a plugin is refused: a core name")
        let unprefixed = namespaceRefusal(MisnamedCommandFixture.unprefixed, owner: "tabs", in: registry)
        check(!unprefixed.accepted && unprefixed.line?.contains("<plugin>:<verb>") == true, "tabs without a verb is refused")
        let verbless = namespaceRefusal(MisnamedCommandFixture.verbless, owner: "tabs", in: registry)
        check(!verbless.accepted && verbless.line?.contains("verb after the colon") == true, "tabs: is refused")
        let foreign = namespaceRefusal(MisnamedCommandFixture.foreign, owner: "tabs", in: registry)
        check(!foreign.accepted && foreign.line?.contains("plugin's own name") == true, "other:ping for owner tabs is refused")
        let uppercased = namespaceRefusal(MisnamedCommandFixture.uppercased, owner: "tabs", in: registry)
        check(!uppercased.accepted && uppercased.line?.contains("lowercase letters, digits and hyphens") == true,
              "tabs:Toggle is refused: an uppercase verb")
        let underscored = namespaceRefusal(MisnamedCommandFixture.underscored, owner: "tabs", in: registry)
        check(!underscored.accepted && underscored.line?.contains("lowercase letters, digits and hyphens") == true,
              "tabs:ping_all is refused: an underscore in the verb")
        check(registry.names.isEmpty, "a refused command leaves no name behind")
        check(namespaceRefusal(TabsCommandFixture.ping, owner: "tabs", in: registry).accepted, "tabs:ping for owner tabs is accepted")
        let twice = namespaceRefusal(TabsCommandFixture.ping, owner: "tabs", in: registry)
        check(!twice.accepted && twice.line?.contains("declared twice") == true
                && registry.command(named: "tabs:ping")?.spec.usage == "tabs:ping",
              "tabs:ping registered twice: the second is refused and the first stays")
        check(registry.add(TabsCommandFixture.toggle, owner: "tabs") && registry.add(WallpaperCommandFixture.toggle, owner: "wallpaper"),
              "tabs:toggle and wallpaper:toggle coexist")
        check(registry.names == ["tabs:ping", "tabs:toggle", "wallpaper:toggle"], "names holds the accepted command of every owner")
        check(registry.command(named: "wallpaper:toggle")?.owner == "wallpaper", "a registered command remembers its owner")
        check(Ipc.coreCommandNames == [
            "status", "reload-config", "prepare-restart", "close",
            "panel", "focus", "workspace", "move", "pan", "columns", "move-node-to-workspace",
            "grid",
        ], "the core command names are the twelve core commands")
        check(
            Ipc.parseArguments(["grid"])?.args == [] && Ipc.parseArguments(["grid", "off", "--monitor", "7"])
                == Ipc.Request(command: "grid", args: ["off", "--monitor", "7"]),
            "grid parses with no argument and passes the arguments it is given"
        )
        check(Ipc.movedCommandNames == ["fullscreen", "measure-corners", "zen", "overview"],
              "the names a core feature moved out of the daemon keeps are fullscreen, measure-corners, zen and overview")
        check(namespaceRefusal(
                PluginCommandSpec(usage: "measure-corners") { _, _ in .success() },
                owner: "active-border", in: PluginCommands()
              ).accepted,
              "a moved core name is accepted without the plugin's prefix")
        let movedTwice = PluginCommands()
        _ = capturedStderr {
            _ = movedTwice.add(PluginCommandSpec(usage: "measure-corners") { _, _ in .success() }, owner: "active-border")
        }
        check(!namespaceRefusal(
                PluginCommandSpec(usage: "measure-corners") { _, _ in .success() },
                owner: "wallpaper", in: movedTwice
              ).accepted,
              "the second owner of a moved core name is refused")
        check(Ipc.coreCommandNames.allSatisfy { Ipc.parseArguments([$0])?.command == $0 },
              "every name in Ipc.coreCommandNames parses through parseArguments with no plugin commands")
        check(["toggle", "ping", "wallpaper", "caps-overlay"].allSatisfy { Ipc.parseArguments([$0]) == nil },
              "no other unprefixed name does: toggle, ping, wallpaper, caps-overlay")
        check(Ipc.parseArguments(["wallpaper:toggle"], pluginCommands: installed)?.command == "wallpaper:toggle"
                && Ipc.parseArguments(["wallpaper:toggle"], pluginCommands: ["tabs:ping"]) == nil,
              "wallpaper:toggle parses only when it is in the plugin set")
        check(foreign.line?.hasPrefix(#"[wm] plugin tabs: command "other:ping <id>" refused: "#) == true,
              "the refusal line names owner, usage and rule")
    }

    mutating func daemonPluginHalves() {
        let entries: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
            (name: "solo", daemon: nil, bar: BarOnlyModule.Feature.self),
            (name: "both", daemon: BothModule.Feature.self, bar: BothModule.Feature.self),
            (name: "daemon", daemon: DaemonOnlyModule.Feature.self, bar: nil),
        ]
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
}
