import Foundation

public typealias SelfTestSuite = (inout SelfTest) -> Void

public protocol PluginSelfTests {
    static var selfTests: [SelfTestSuite] { get }
    /// Development benches the plugin ships for the diagnostics binary, each chosen by one argument.
    static var benches: [PluginBench] { get }
}

public struct PluginBench {
    public let argument: String
    public let run: ([String]) -> Int32

    public init(_ argument: String, _ run: @escaping ([String]) -> Int32) {
        self.argument = argument
        self.run = run
    }
}

public extension PluginSelfTests {
    static var benches: [PluginBench] { [] }
}
