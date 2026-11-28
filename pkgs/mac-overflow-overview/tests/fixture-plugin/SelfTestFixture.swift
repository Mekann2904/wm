import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in fixturePingCommand(&test) },
        { test in fixtureBarHalf(&test) },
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
