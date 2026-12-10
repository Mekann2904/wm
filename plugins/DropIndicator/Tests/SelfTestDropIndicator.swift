@testable import DropIndicator
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in dropFeedbackPolicyRules(&test) },
        { test in dropIndicatorFeatureRules(&test) },
    ]
}

func dropFeedbackPolicyRules(_ test: inout SelfTest) {
    let slot = Box(x: 10, y: 20, width: 300, height: 200)
    let target = DropTarget(window: WindowId(7), monitor: MonitorId(1), slot: slot)
    var policy = DropFeedbackPolicy()
    test.check(policy.slot(for: target) == nil, "a policy that has not started outlines nothing")
    policy.start()
    test.check(policy.slot(for: target) == slot, "a started policy outlines the reported slot")
    test.check(policy.slot(for: nil) == nil, "a report without a target hides")
    policy.stop()
    test.check(policy.slot(for: target) == nil, "a stopped policy outlines nothing")
}

func dropIndicatorFeatureRules(_ test: inout SelfTest) {
    let host = FakePluginHost()
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-drop-indicator-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let feature = Feature(context: PluginContext(
        config: Config(), host: host, settings: PluginSettings.fixture([:], plugin: "drop-indicator"),
        stateDirectory: directory
    ))
    test.check(host.dropTargetObservers.isEmpty, "before start the plugin observes no drop")
    feature.start()
    feature.start()
    test.check(host.dropTargetObservers.count == 1, "start registers one body, called once or twice")
    feature.stop()
    test.check(host.dropTargetObservers.count == 1, "stop keeps the body, as every registration lives for the daemon; the policy hides")
}
