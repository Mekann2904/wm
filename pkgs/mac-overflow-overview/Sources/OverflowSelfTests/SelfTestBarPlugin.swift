@testable import OverflowKit
import AppKit
import Foundation

private enum PluginOrderLog {
    static var entries: [String] = []
}

private final class OrderedPlugin: BarPlugin {
    private let label: String

    init(context: BarContext) {
        label = context.settings.name
    }

    func start() {
        PluginOrderLog.entries.append("start \(label)")
    }

    func stop() {
        PluginOrderLog.entries.append("stop \(label)")
    }

    func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
}

private final class EmptyPlugin: BarPlugin {
    init(context: BarContext) {}

    func start() {}

    func stop() {}

    func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
}

private final class ExtentPlugin: BarPlugin {
    private let extent: CGFloat

    init(context: BarContext) {
        extent = CGFloat(context.settings.int("extent", default: 0))
    }

    func start() {}

    func stop() {}

    func makeItem(for slot: BarSlot) -> (any BarItem)? {
        PluginItem(extent)
    }
}

private final class SectionPlugin: BarPlugin {
    private let extent: CGFloat

    init(context: BarContext) {
        extent = CGFloat(context.settings.int("extent", default: 0))
    }

    func start() {}

    func stop() {}

    func makeItem(for slot: BarSlot) -> (any BarItem)? {
        guard slot == .section else { return nil }
        return PluginItem(extent)
    }
}

private final class PluginItem: NSView, BarItem {
    var onExtentChanged: (() -> Void)?
    private let width: CGFloat

    init(_ width: CGFloat) {
        self.width = width
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    var extent: CGFloat { width }
}

private enum BarOnlyModule {
    final class Feature: BarPlugin {
        init(context: BarContext) {}

        func start() {}

        func stop() {}

        func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
    }
}

private enum BothModule {
    final class Feature: OverflowPlugin, BarPlugin {
        init(context: PluginContext) {}

        init(context: BarContext) {}

        func start() {}

        func stop() {}

        func makeItem(for slot: BarSlot) -> (any BarItem)? { nil }
    }
}

private enum DaemonOnlyModule {
    final class Feature: OverflowPlugin {
        init(context: PluginContext) {}

        func start() {}
    }
}

extension SelfTest {
    mutating func barPluginContract() {
        barPluginLifecycleOrder()
        barPluginSlotItems()
        barPluginSectionItems()
        barPluginConfigReport()
        daemonPluginHalves()
    }

    private mutating func barPluginLifecycleOrder() {
        PluginOrderLog.entries = []
        let controller = BarController(
            config: Config(),
            barPlugins: [
                ("first", OrderedPlugin(context: BarContext(settings: .fixture([:], plugin: "first")))),
                ("second", OrderedPlugin(context: BarContext(settings: .fixture([:], plugin: "second")))),
            ]
        )
        controller.startPlugins()
        controller.stopPlugins()
        check(
            PluginOrderLog.entries == [
                "start plugin.first", "start plugin.second",
                "stop plugin.second", "stop plugin.first",
            ],
            "the bar starts its plugins in plugin order and stops them reversed"
        )
    }

    private mutating func barPluginSlotItems() {
        let controller = BarController(
            config: Config(),
            barPlugins: [
                ("silent", EmptyPlugin(context: BarContext(settings: .fixture([:], plugin: "silent")))),
                ("flat", ExtentPlugin(context: BarContext(settings: .fixture(["extent": "0"], plugin: "flat")))),
                ("wide", ExtentPlugin(context: BarContext(settings: .fixture(["extent": "40"], plugin: "wide")))),
                ("narrow", ExtentPlugin(context: BarContext(settings: .fixture(["extent": "30"], plugin: "narrow")))),
            ]
        )
        let items = controller.makeItems(for: .leading)
        check(
            items.map(\.extent) == [0, 40, 30],
            "a plugin with no item for a slot adds nothing, and the plugins' items follow each other in plugin order"
        )
        let view = BarPanelView(frame: NSRect(x: 0, y: 0, width: 1600, height: 57))
        view.setLeadingItems(items)
        check(
            !items[0].isPlaced && items[0].frame == .zero
                && items[1].isPlaced && items[1].frame == NSRect(x: 714, y: 0, width: 40, height: 57)
                && items[2].isPlaced && items[2].frame == NSRect(x: 762, y: 0, width: 30, height: 57),
            "a zero-extent item gets no frame, and the placed plugins pack right to left in plugin order"
        )
    }

    private mutating func barPluginSectionItems() {
        let controller = BarController(
            config: Config(),
            barPlugins: [
                ("tall", SectionPlugin(context: BarContext(settings: .fixture(["extent": "58"], plugin: "tall")))),
                ("short", SectionPlugin(context: BarContext(settings: .fixture(["extent": "30"], plugin: "short")))),
            ]
        )
        let sections = controller.makeItems(for: .section)
        check(
            sections.map(\.extent) == [58, 30]
                && controller.makeItems(for: .heading).isEmpty
                && controller.makeItems(for: .leading).isEmpty,
            "the plugins' section items are the bar's whole side column, in plugin order, and the slots a plugin supplies nothing for stay empty"
        )
    }

    private mutating func barPluginConfigReport() {
        let load = Config.parse("[plugin.ghost]\n[plugin.solo]\n")
        let issues = BarMain.configIssues(
            load: load,
            plugins: [("solo", daemon: nil, bar: BarOnlyModule.Feature.self)],
            settings: [load.settings(for: "solo")]
        )
        check(
            issues.map(\.section) == ["plugin.ghost"]
                && issues.first?.message == "section [plugin.ghost] belongs to no installed plugin",
            "the bar reports a section no installed plugin names as unclaimed and leaves a bar-only plugin's section claimed"
        )
    }

    private mutating func daemonPluginHalves() {
        let entries: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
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
