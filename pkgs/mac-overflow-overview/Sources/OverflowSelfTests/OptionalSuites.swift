extension SelfTest {
    /// Suites that cover the optional status-bar host; empty without it.
    mutating func barSuites() { barDisplayRules(); barItemRules(); barPluginContract() }
}
