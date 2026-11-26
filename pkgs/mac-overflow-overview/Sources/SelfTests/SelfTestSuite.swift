import Foundation

public typealias SelfTestSuite = (inout SelfTest) -> Void

public protocol PluginSelfTests {
    static var selfTests: [SelfTestSuite] { get }
}
