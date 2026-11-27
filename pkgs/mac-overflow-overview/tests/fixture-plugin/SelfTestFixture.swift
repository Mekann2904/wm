import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in fixturePingCommand(&test) }
    ]
}

func fixturePingCommand(_ test: inout SelfTest) {
    let command = Feature.commands.first
    test.check(command?.usage == "fixture:ping", "the command is registered as fixture:ping")
    let response = command?.run(Feature(), [])
    test.check(response?.ok == true && response?.result == "pong", "fixture:ping answers ok with pong")
}
