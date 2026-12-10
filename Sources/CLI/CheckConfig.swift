import Foundation
@testable import WmCore

/// `wm check-config [--config PATH]`: what a configuration's file says, without a daemon, a
/// bar or a plugin running: an unknown key, a section no installed plugin claims, a bind that
/// names no command. The keys a plugin does not read are the daemon's to report, once the
/// plugin has run. The exit status is 1 with an issue, so a build that renders a
/// configuration can refuse one the daemon would complain about. A missing file is an issue
/// here where the daemon would start on its defaults.
func checkConfig(path: String) -> Int32 {
    guard FileManager.default.fileExists(atPath: path) else {
        FileHandle.standardError.write(Data("[wm] config: there is no file at \(path)\n".utf8))
        return 1
    }
    var load = ConfigLoad()
    do {
        load = try Config.load(path: path)
    } catch {
        load = ConfigLoad(issues: [
            ConfigIssue(line: 0, section: "root", message: "cannot read the config file: \(error)")
        ])
    }
    let linked = InstalledPlugins.plugins.map(\.name)
    let commands = Set(InstalledPlugins.plugins.flatMap { $0.daemon?.commands ?? [] }.map(\.name))
    let report = ConfigIssueReport(
        ConfigurationReview.review(load, linked: linked, settings: [], commands: commands).issues
    )
    for issue in report.lines {
        FileHandle.standardError.write(Data("[wm] config: \(issue)\n".utf8))
    }
    print(report.count == 0 ? "config: no issues (\(linked.count) plugins linked)" : "config: \(report.count) issue(s)")
    return report.count == 0 ? 0 : 1
}
