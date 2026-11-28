@testable import OverflowKit
import Foundation

extension SelfTest {
    func configIssues(_ text: String) -> [ConfigIssue] {
        Config.parse(text).issues
    }

    mutating func settingsOwnership() {
        configIssuesAreReportedPerLine()
        pluginSettingsAreReadThroughTheCursor()
    }

    mutating func configIssuesAreReportedPerLine() {
        let badInt = Config.parse("visible-columns = x")
        check(
            badInt.config.visibleColumns == 2
                && badInt.issues == [ConfigIssue(
                    line: 1, section: "root",
                    message: "invalid value `x` for `visible-columns`; the line is skipped"
                )],
            "a bad int keeps 2 and reports its line"
        )

        let badRange = Config.parse("visible-columns = 0")
        check(
            badRange.config.visibleColumns == 2
                && badRange.issues == [ConfigIssue(
                    line: 1, section: "root",
                    message: "`visible-columns` = 0 is outside 2...4; the key keeps its default"
                )],
            "a bad range keeps the default and reports the key at the line it was parsed from"
        )

        let cross = Config.parse("[capture]\nframe-interval-ms = 40\nidle-frame-interval-ms = 20")
        check(
            cross.config.captureFrameIntervalMs == Config().captureFrameIntervalMs
                && cross.config.captureIdleFrameIntervalMs == Config().captureIdleFrameIntervalMs
                && cross.issues.count == 1,
            "idle-frame-interval-ms below frame-interval-ms resets both keys and reports once"
        )

        let hinted = configIssues("[layout]\nduration-ms = 100")
        check(
            hinted.map(\.message) == ["unknown key `duration-ms` in [layout]; the key belongs to [animation]"],
            "an unknown key names the one section that knows it"
        )

        let unhinted = configIssues("[bar]\nwidth-fraction = 2")
        check(
            unhinted.map(\.message) == ["unknown key `width-fraction` in [bar]"],
            "an unknown key two sections know carries no hint"
        )

        let malformed = configIssues("[panel]\nnonsense")
        check(
            malformed.map(\.message) == ["cannot parse `nonsense` as `key = value`"],
            "a malformed line is reported and skipped"
        )

        let misnamed = configIssues("[panel.app.]\nbundle-identifier = \"x\"\n[panel.app.a.b]\nbundle-identifier = \"y\"")
        check(
            misnamed.map(\.line) == [1, 3]
                && misnamed.allSatisfy { $0.message.hasPrefix("wrongly named section") },
            "a wrongly named panel app section is reported and skipped"
        )

        let missing = try? Config.load(path: "/tmp/u6-missing-\(UUID().uuidString)/config.toml")
        check(
            missing?.config == Config() && missing?.sections.isEmpty == true && missing?.issues.isEmpty == true,
            "a missing file is every default, no section and no issue"
        )
    }
}
