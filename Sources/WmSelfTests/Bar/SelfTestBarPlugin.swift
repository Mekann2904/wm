import AppKit
import Foundation
import WmCore
import WmBarHost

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

extension SelfTest {
    mutating func barPluginContract() {
        barPluginLifecycleOrder()
        barPluginSlotItems()
        barPluginSectionItems()
        barPluginConfigReport()
        barHostWithoutHalf()
    }

    private mutating func barHostWithoutHalf() {
        check(!BarMain.hasHalf(in: []), "a bar with no plugin has no half to host")
        check(
            !BarMain.hasHalf(in: [(name: "panel", daemon: PanelCommandFixture.self, bar: nil)]),
            "a bar whose plugins have no bar half has nothing to show"
        )
        check(
            BarMain.hasHalf(in: [
                (name: "panel", daemon: PanelCommandFixture.self, bar: nil),
                (name: "first", daemon: nil, bar: OrderedPlugin.self),
            ]),
            "a bar with a bar half has something to show"
        )
    }

    private mutating func barPluginLifecycleOrder() {
        PluginOrderLog.entries = []
        let controller = BarController(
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
        let issues = BarMain.report(
            load: load,
            plugins: [("solo", daemon: nil, bar: BarOnlyModule.Feature.self)],
            settings: [load.settings(for: "solo")]
        )
        check(
            issues.map(\.section) == ["plugin.ghost"]
                && issues.first?.message == "section [plugin.ghost] belongs to no installed plugin",
            "the bar reports a section no installed plugin names as unclaimed and leaves a bar-only plugin's section claimed"
        )
        let unread = Config.parse("[plugin.solo]\ncolour = \"red\"\n")
        check(
            BarMain.report(
                load: unread, plugins: [("solo", daemon: nil, bar: BarOnlyModule.Feature.self)],
                settings: [unread.settings(for: "solo")]
            ).map(\.message) == ["key `colour` was not read"],
            "the bar reports the keys a bar plugin did not read"
        )
    }
}
