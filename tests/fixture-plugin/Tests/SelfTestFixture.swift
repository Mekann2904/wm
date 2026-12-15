@testable import Fixture
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in fixturePingCommand(&test) },
        { test in fixtureBarHalf(&test) },
        { test in fixtureProviderReplacesTheShippedOne(&test) },
        { test in fixtureHearsTheDropTargets(&test) },
        { test in fixtureReplacesTheOverview(&test) },
        { test in fixtureClaimsLayoutAndInput(&test) },
        { test in fixtureReadsItsTable(&test) },
    ]
}

func fixturePingCommand(_ test: inout SelfTest) {
    let command = Feature.commands.first
    test.check(command?.usage == "fixture:ping", "the command is registered as fixture:ping")
    let response = command?.run(Feature(), [])
    test.check(response?.ok == true && response?.result == "pong", "fixture:ping answers ok with pong")
}

func fixtureBarHalf(_ test: inout SelfTest) {
    let plugin: any BarPlugin = Feature(context: BarContext(settings: .fixture([:])))
    test.check(
        [BarSlot.leading, .heading, .section].allSatisfy { plugin.makeItem(for: $0) == nil },
        "the fixture's bar half constructs and has nothing to show in any slot"
    )
}

/// The kernel's drop reports reach a plugin through the host alone: a second user of the
/// hook hears where a drag would land, and hears the drag end.
func fixtureHearsTheDropTargets(_ test: inout SelfTest) {
    let kernel = DropTargetKernelFixture()
    let feedback = FixtureDropFeedback()
    feedback.observe(kernel.host)
    let dragged = kernel.windows[0]

    kernel.movePointer(to: kernel.point(at: kernel.windows[2]))
    kernel.drag(dragged)
    let target = feedback.last
    test.check(target?.window == dragged && target?.monitor == kernel.monitor.id,
               "the plugin hears the dragged window and its monitor through the host")
    test.check(feedback.reports.count == 1, "one preview, one report")
    let hovered = kernel.frames()[kernel.windows[2]]!
    test.check(target?.slot.x == hovered.x && target?.slot.width == hovered.width,
               "the reported slot lies in the column the pointer is over")

    kernel.movePointer(to: kernel.offScreen)
    kernel.drag(dragged)
    test.check(feedback.last == nil, "a pointer no display holds clears the target")

    kernel.movePointer(to: kernel.point(at: kernel.windows[2]))
    kernel.drag(dragged)
    let beforeDrop = feedback.last
    kernel.drop(dragged)
    test.check(feedback.last == nil, "the drop clears the target")
    let landed = kernel.frames()[dragged]
    test.check(landed.map { abs($0.x - beforeDrop!.slot.x) < 0.01 && abs($0.y - beforeDrop!.slot.y) < 0.01
        && abs($0.width - beforeDrop!.slot.width) < 0.01 && abs($0.height - beforeDrop!.slot.height) < 0.01 } == true,
        "the slot the plugin heard is the frame the kernel lands the window in")

    kernel.layout([[dragged], [kernel.windows[1]], [kernel.windows[2]]])
    let second = kernel.frames()[kernel.windows[1]]!
    kernel.movePointer(to: Point(x: second.x + second.width - 12, y: second.y + second.height - 12))
    kernel.drag(dragged)
    let turned = feedback.last
    kernel.drop(dragged)
    let afterTurn = kernel.frames()[dragged]
    test.check(turned != nil && afterTurn.map { kernel.monitor.workArea.contains(Point(x: $0.x + 1, y: $0.y + 1)) } == true
        && turned.map { abs($0.slot.x - afterTurn!.x) < 0.01 && abs($0.slot.y - afterTurn!.y) < 0.01 } == true,
        "a drop that turns the page is reported where it will stand, on the display")
}

/// The overview is a role a plugin claims: a second outlet takes it when no feature holds
/// it, hears every ask the kernel makes, and reads the kernel through the claim alone.
func fixtureReplacesTheOverview(_ test: inout SelfTest) {
    let kernel = OverviewKernelFixture()
    let overview = FixtureOverview()
    test.check(kernel.construct { overview.claim(kernel.host) }, "the fixture claims the overview of a kernel that has none")
    test.check(!kernel.construct { FixtureOverview().claim(kernel.host) }, "the role keeps its first owner")
    let cards = overview.cards(on: kernel.monitor.id)
    test.check(cards?.workspaces == 2 && cards?.active == 0, "the source gives the monitor's two workspaces and the active one")
    test.check(cards.map { $0.area.width > 0 && $0.area.height > 0 } == true, "and the area the cards are laid out in")
    test.check(overview.reads(kernel.monitor.id) == FixtureOverview.OverviewReads(
        activeID: kernel.activeWorkspaceID(), floats: [kernel.windows[1]],
        first: [[kernel.windows[0]]], second: [[kernel.windows[2]]]
    ), "the store as the overview reads it: the active workspace's floats and each workspace's own layout")

    overview.open()
    test.check(overview.isOpen && overview.openedAt != nil, "an open asks the kernel and keeps its own state")
    kernel.captureFrameArrives(kernel.windows[1])
    test.check(overview.asks.frames == [kernel.windows[1]], "a capture frame reaches the outlet through the kernel")

    kernel.switchWorkspace(to: 2)
    test.check(overview.asks.workspaceChanges == [kernel.monitor.id], "a workspace switch reaches the outlet")
    kernel.rebuildContext()
    test.check(overview.asks.contextChanges == [kernel.monitor.id], "a rebuild of the display's context reaches the outlet")
    kernel.reloadConfiguration()
    test.check(overview.asks.closes == [false] && overview.asks.refreshes == 0,
               "a reload of the configuration closes the overview")
    kernel.switchWorkspace(to: 1)
    kernel.lose(kernel.windows[2])
    test.check(overview.asks.refreshes == 1, "a window that goes, and prunes its inactive workspace, asks for one redraw")
    test.check(overview.cards(on: kernel.monitor.id)?.workspaces == 1, "the source gives the pruned store")
    kernel.captureFrameArrives(kernel.windows[1])
    test.check(overview.asks.frames == [kernel.windows[1]],
               "a capture frame after the close reaches the outlet no more: the kernel wants no picture")
    kernel.restore()
    test.check(overview.asks.closes == [false, true] && !overview.isOpen, "a restore closes the outlet at once")
    kernel.switchWorkspace(to: 2)
    test.check(overview.asks.workspaceChanges.count == 3, "the role is held for the daemon's life: the kernel keeps asking")
}

/// The provider of this plugin runs a real engine in place of the shipped one: the
/// kernel hands it the operations, ends them, lands the layout and keeps its deadline,
/// whatever the provider answers about what is in flight.
func fixtureProviderReplacesTheShippedOne(_ test: inout SelfTest) {
    let kernel = TransitionKernelFixture()
    let provider = FixtureTransitions()
    test.check(kernel.claim(provider), "a provider outside plugins/Transitions takes the transition slot")
    test.check(!kernel.claim(FixtureTransitions()), "the slot keeps its first owner")

    kernel.stir()
    test.check(provider.publications.count == 1 && provider.operations.count == 1,
               "the relayout reaches the provider as one publication")
    test.check(provider.publications.first == kernel.layoutTargets(),
               "the publication carries the layout's resolved frames")
    test.check(kernel.layoutLanded, "the frames the provider asks of its operation are the layout")
    test.check(provider.liveOperation?.isLive == false, "the kernel ended the operation its provider settled")
    test.check(!kernel.hasActiveTransition, "no transition is live once the provider settled")
    test.check(provider.cancellations == 0 && provider.refused.isEmpty,
               "a publication the provider settled is neither cancelled nor refused")
    test.check(kernel.deadlineArms == 1 && kernel.deadlineCancellations == 1,
               "the kernel armed one deadline for the operation and cancelled it at the end")

    kernel.switchWorkspace(toIndex: 1)
    test.check(provider.covers == 1, "a workspace switch reaches the provider as one cover")
    test.check(kernel.hasActiveTransition, "the kernel holds the switch while the cover stands, though the provider reports nothing in flight")
    kernel.pump { !kernel.hasActiveTransition }
    test.check(!kernel.hasActiveTransition && provider.liveOperation?.isLive == false,
               "the cover's settle ends the operation")
    test.check(kernel.layoutLanded, "the frames of the switched-to workspace landed under the cover")
    test.check(provider.cancellations == 0, "a cover that settled is not cancelled")

    kernel.switchWorkspace(toIndex: 0)
    let stopped = provider.liveOperation
    kernel.stopTransitions()
    test.check(stopped?.isLive == false && !kernel.hasActiveTransition, "the kernel's stop ends the operation")
    test.check(provider.cancellations == 1, "and tells the provider to cancel afterwards")
    test.check(kernel.layoutLanded, "the kernel lands the layout of the switch it stopped")
    let stray = Box(x: -9_000, y: 100, width: 400, height: 400)
    stopped?.applyFrame(kernel.windows[0], stray)
    test.check(!kernel.frames().values.contains(stray), "the kernel refuses a landing of an ended operation")
    test.check(stopped?.dispatchFrame(kernel.windows[0], stray) == false,
               "and answers false to a motion frame of an ended operation")
    var turned = false
    DispatchQueue.main.async { turned = true }
    kernel.pump { turned }
    test.check(!kernel.hasActiveTransition && kernel.layoutLanded && provider.cancellations == 1,
               "the stopped cover's late reveal and settle change nothing")

    provider.neverSettles = true
    kernel.switchWorkspace(toIndex: 1)
    let expired = provider.liveOperation
    test.check(provider.covers == 3 && kernel.hasActiveTransition,
               "a cover whose provider never settles stays live until the kernel ends it")
    kernel.passDeadlines()
    test.check(expired?.isLive == false && !kernel.hasActiveTransition,
               "the kernel's deadline ends an operation its provider never settles")
    test.check(provider.cancellations == 2, "and tells the provider to cancel")
    test.check(kernel.layoutLanded, "and lands the layout itself")
    test.check(kernel.deadlineArms == 4 && kernel.deadlineCancellations == 4,
               "every operation so far armed one deadline and cancelled exactly one")

    provider.coversNothing = true
    kernel.switchWorkspace(toIndex: 0)
    test.check(provider.slides == 1 && provider.covers == 3, "a switch the provider does not cover reaches it as one slide")
    test.check(kernel.layoutLanded && !kernel.hasActiveTransition, "the slide lands through its operation and the kernel ends it")
    test.check(provider.liveOperation?.isLive == false && provider.cancellations == 2,
               "the cover the provider refused is released without a cancellation")
    test.check(kernel.deadlineArms == 6 && kernel.deadlineCancellations == 6,
               "the refused cover and the slide each armed one deadline and cancelled it")
}

/// The fixture claims the layout and the input extension from its `init`, on a kernel with
/// the daemon's input controller: the kernel's layout asks and focus holds reach that
/// implementation, a second claimant takes neither, and a plugin built behind a claimant is
/// asked nothing.
func fixtureClaimsLayoutAndInput(_ test: inout SelfTest) {
    let kernel = OverviewKernelFixture()
    kernel.installInput()
    let feature = kernel.construct {
        Feature(context: PluginContext(
            config: kernel.configuration, host: kernel.host,
            settings: PluginSettings.fixture([:], plugin: "fixture"),
            stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        ))
    }
    test.check(!kernel.construct { kernel.host.claim(layoutExtension: FixtureLayout()) }
               && !kernel.construct { kernel.host.claim(inputExtension: FixtureInput()) },
               "a second claimant takes neither the layout nor the input extension")

    kernel.newcomer(999_901)
    kernel.setGrid(on: true)
    let left = Point(x: kernel.monitor.frame.x + 120, y: 600)
    let floating = kernel.frame(of: 999_602).map { box in
        Point(x: box.x + box.width / 2, y: box.y + box.height / 2)
    }
    _ = kernel.click(at: left)
    kernel.mouseDown(at: left)
    test.check(feature.layout.newcomers == [999_901] && feature.layout.interactionAsks == 1
               && feature.input.releases == 1,
               "the kernel asks the layout claimant about a newcomer and its interaction frame, and a mouse-down "
               + "asks the input claimant to let go of the focus "
               + "(newcomers \(feature.layout.newcomers.count), interaction \(feature.layout.interactionAsks), "
               + "releases \(feature.input.releases))")

    let held = kernel.host.focusedWindowID
    kernel.pointerTick(at: left)
    let asked = feature.input.holdAsks
    feature.input.holds = true
    if let floating { kernel.pointerTick(at: floating) }
    test.check(asked >= 1 && floating != nil && held == 999_601 && kernel.host.focusedWindowID == held,
               "a pointer tick asks the input claimant whether it holds the focus, and a hold keeps the focus where it was "
               + "(asks \(asked), held \(String(describing: held)), focus \(String(describing: kernel.host.focusedWindowID)))")
    feature.input.holds = false
    if let floating { kernel.pointerTick(at: floating) }
    test.check(kernel.host.focusedWindowID == 999_602,
               "without the hold the same tick moves the focus to the floating window under it")

    kernel.host.setOverlayRetreat(on: true, monitorID: kernel.monitor.id)
    kernel.switchWorkspace(to: 2)
    test.check(feature.layout.dismissals == 1, "a dismissal reaches the layout claimant")

    let other = OverviewKernelFixture()
    other.installInput()
    let layoutProbe = FixtureLayout()
    let inputProbe = FixtureInput()
    other.construct {
        _ = other.host.claim(layoutExtension: layoutProbe)
        _ = other.host.claim(inputExtension: inputProbe)
    }
    let unselected = other.construct {
        Feature(context: PluginContext(
            config: other.configuration, host: other.host,
            settings: PluginSettings.fixture([:], plugin: "fixture"),
            stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        ))
    }
    other.newcomer(999_902)
    other.setGrid(on: true)
    let otherLeft = Point(x: other.monitor.frame.x + 120, y: 600)
    _ = other.click(at: otherLeft)
    other.mouseDown(at: otherLeft)
    other.pointerTick(at: otherLeft)
    test.check(layoutProbe.newcomers == [999_902] && layoutProbe.interactionAsks >= 1 && inputProbe.releases == 1 && inputProbe.holdAsks >= 1
               && unselected.layout.newcomers.isEmpty && unselected.layout.interactionAsks == 0
               && unselected.input.holdAsks == 0 && unselected.input.releases == 0,
               "behind a claimant the fixture's own implementations are asked nothing, while the claimant is asked everything "
               + "(probe newcomers \(layoutProbe.newcomers.count), interaction \(layoutProbe.interactionAsks), "
               + "releases \(inputProbe.releases), holds \(inputProbe.holdAsks); "
               + "own newcomers \(unselected.layout.newcomers.count), interaction \(unselected.layout.interactionAsks), "
               + "holds \(unselected.input.holdAsks), releases \(unselected.input.releases))")
}

/// A plugin's table comes through `tables(under:)` in file order, each entry read with the
/// accessors; an entry the plugin never asks for is one line at its header, and a value of the
/// wrong type keeps the key's default and is reported.
func fixtureReadsItsTable(_ test: inout SelfTest) {
    let settings = PluginSettings.fixture(
        [:],
        tables: [("pet.2", ["name": "\"coal\"", "kind": "\"dog\""]), ("pet.1", ["name": "\"reo\""])],
        plugin: "fixture")
    let pets = Feature.readPets(settings)
    test.check(
        pets == [Feature.Pet(name: "coal", kind: "dog"), Feature.Pet(name: "reo", kind: "cat")],
        "the fixture's table reads in file order, whatever the entries are named, with a missing key at its default"
    )
    test.check(settings.read.isEmpty && settings.report.isEmpty, "a table whose keys are all read reports nothing")

    let unasked = PluginSettings.fixture([:], tables: [("pet.1", ["name": "\"reo\""])], plugin: "fixture")
    test.check(
        unasked.report.map(\.description) == ["line 2, [plugin.fixture.pet.1]: table [plugin.fixture.pet.1] was not read"],
        "a table the plugin never asks for is reported once, at its header"
    )

    let wrong = PluginSettings.fixture([:], tables: [("pet.1", ["kind": "3"])], plugin: "fixture")
    _ = Feature.readPets(wrong)
    test.check(
        wrong.report.map(\.description)
            == ["line 3, [plugin.fixture.pet.1]: invalid value `3` for `kind`; the key keeps its default"],
        "a value of the wrong type in a table keeps the key's default and is reported with its line"
    )
}
