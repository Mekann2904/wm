import Foundation
import WmCore
import WmKernel
import WmRuntime

extension SelfTest {
    static let fixtureConfig = """
    visible-columns = 3

    [animation]
    duration-ms = slow

    [layout]
    duration-ms = 100

    [capture]
    frame-interval-ms = 40
    idle-frame-interval-ms = 20

    [panel]
    nonsense
    bundle-identifier = "x"

    [panel.app.x]
    bundle-identifier = "y"

    [tabs]
    width = 3

    [plugin.caps-overlay]
    enabled = false
    colour = "red"

    [plugin.wallpaper]
    directory = "~/Pictures"
    """

    func configIssues(_ text: String) -> [ConfigIssue] {
        Config.parse(text).issues
    }

    mutating func settingsOwnership() {
        windowRuleIntake()
        configIssuesAreReportedPerLine()
        configHeaderCommentKeepsTheSection()
        configCommentAfterAQuotedValueKeepsTheValue()
        configBracketInsideAHeaderComment()
        configQuotedKeyHoldsAnEqualsSign()
        unclaimedSectionsAreReportedOnce()
        fixtureConfigIsReportedLineByLine()
        statusCarriesTheConfigIssues()
        pluginSettingsAreReadThroughTheCursor()
        configurationReviewIsOneList()
    }

    /// A registry that accepted one command for `owner`.
    private func registryDeclaring(_ usage: String, owner: String) -> CommandRegistry {
        var registry = CommandRegistry()
        registry.declare(PluginCommandSpec(usage: usage) { _, _ in .success() }, owner: owner)
        return registry
    }

    mutating func configurationReviewIsOneList() {
        let text = "bogus = 1\n\n[plugin.ghost]\n[binds]\ncmd+q = \"focus\"\ncmd+w = \"tabs:toggle\"\n\n[plugin.wallpaper]\nunknown = \"x\"\n"
        let load = Config.parse(text)
        let fileIssue = "line 1, [root]: unknown key `bogus` in [root]"
        let ghost = "line 3, [plugin.ghost]: section [plugin.ghost] belongs to no installed plugin"
        let bare = ConfigurationReview.review(load, linked: [], settings: [], registry: CommandRegistry())
        check(
            bare.issues.map(\.description) == [
                fileIssue, ghost,
                "line 8, [plugin.wallpaper]: section [plugin.wallpaper] belongs to no installed plugin",
                "line 6, [binds]: `tabs:toggle` is an unknown command; the line is skipped",
            ] && bare.binds.table.count == 1,
            "the review lists the file's issue, the sections no linked plugin claims and each bind that names no command, and keeps the binds that stand"
        )
        let wallpaper = [load.settings(for: "wallpaper")]
        let linked = ConfigurationReview.review(load, linked: ["wallpaper"], settings: wallpaper, registry: registryDeclaring("tabs:toggle", owner: "tabs"))
        check(
            linked.issues.map(\.description) == [
                fileIssue, ghost, "line 9, [plugin.wallpaper]: key `unknown` was not read",
            ] && linked.binds.table.count == 2 && linked.binds.issues.isEmpty,
            "a linked plugin claims its section, reports the keys it did not read, and a command of the build binds"
        )
        check(
            load.issuesWithPlugins(linked: ["wallpaper"], settings: wallpaper).map(\.description)
                == [fileIssue, ghost, "line 9, [plugin.wallpaper]: key `unknown` was not read"],
            "the bar's report is the review without the binds"
        )
        check(
            ConfigurationReview.review(Config.parse("visible-columns = 3"), linked: [], settings: [], registry: CommandRegistry()).issues.isEmpty,
            "a clean configuration reviews to nothing"
        )
        let delegate = Self.isolatedDaemon(load: load, configPath: "", plugins: [], monitors: [])
        check(
            delegate.configIssues == ConfigIssueReport(bare.issues),
            "the daemon notes the review's issues at start"
        )
        let solo: PluginTable = [("solo", daemon: DaemonOnlyModule.Feature.self, bar: nil)]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wm-review-\(UUID().uuidString).toml")
        try? "[plugin.solo]\ncolour = \"blue\"\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let soloDaemon = Self.isolatedDaemon(
            load: Config.parse("[plugin.solo]\ncolour = \"red\"\n"), configPath: file.path, plugins: solo, monitors: []
        )
        let chord = soloDaemon.input.keyMap.request(keyCode: 40, modifiers: [.command, .alternate])
        check(
            soloDaemon.configIssues.lines == ["line 2, [plugin.solo]: key `colour` was not read"] && chord == nil,
            "the daemon notes at start the keys a linked plugin did not read"
        )
        try? "bogus = 1\n[plugin.solo]\ncolour = \"blue\"\n\n[binds]\ncmd+opt+k = \"focus left\"\n"
            .write(to: file, atomically: true, encoding: .utf8)
        _ = soloDaemon.perform(Ipc.Request(command: "reload-config", args: []))
        check(
            soloDaemon.configIssues.lines == [
                "line 1, [root]: unknown key `bogus` in [root]", "line 3, [plugin.solo]: key `colour` was not read",
            ],
            "the daemon notes the review's issues after a reload, over the settings the plugins read again"
        )
        check(
            soloDaemon.input.keyMap.request(keyCode: 40, modifiers: [.command, .alternate])
                == Ipc.Request(command: "focus", args: ["left"]),
            "the daemon binds the keys of the reloaded configuration"
        )
    }

    mutating func workspaceSwitchParsing() {
        let drain = Config.parse("[animation]\nworkspace-switch = \"drain\"")
        check(drain.issues.isEmpty && drain.config.workspaceSwitch == .drain, "workspace-switch reads drain")
        let cover = Config.parse("[animation]\nworkspace-switch = \"cover\"")
        check(cover.issues.isEmpty && cover.config.workspaceSwitch == .cover, "workspace-switch reads cover")
        let unknown = Config.parse("[animation]\nworkspace-switch = \"wipe\"")
        check(unknown.config.workspaceSwitch == .cover && unknown.issues.count == 1
                && unknown.issues[0].line == 2 && unknown.issues[0].section == "animation",
              "an unknown style keeps the default and is reported on its line")
    }

    mutating func configIssuesAreReportedPerLine() {
        let bom = Config.parse("\u{FEFF}visible-columns = 3")
        check(bom.issues.isEmpty && bom.config.visibleColumns == 3,
              "a leading UTF-8 signature does not become part of the first key")
        check(!Config.parse("[ ]").issues.isEmpty, "whitespace alone cannot name a section")
        for (first, last) in [("kitty", "'kitty'"), ("'kitty'", "kitty")] {
            let overrides = Config.parse("[border.corner-radius-overrides]\n\(first) = 5\n\(last) = -2")
            check(overrides.issues.map(\.line) == [3], "invalid override reports its last assignment: \(last)")
        }
        let source = "# desktop\nvisible-columns = 3\n\n[layout]\ninner-gap = bogus\n[binds]\ncmd-k = focus left"
        let unix = Config.parse(source)
        let windows = Config.parse(source.replacingOccurrences(of: "\n", with: "\r\n"))
        check(windows.config.visibleColumns == 3 && windows.issues == unix.issues
                && windows.issues.first?.line == 5 && windows.binds == unix.binds && windows.binds.first?.line == 7,
              "CRLF preserves settings, binding lines and diagnostics after a comment and a blank line")

        let badInt = Config.parse("visible-columns = x\n[layout]\ninner-gap = 5\nouter-gap = wide")
        check(
            badInt.config.visibleColumns == 2
                && badInt.issues == [
                    ConfigIssue(
                        line: 1, section: "root",
                        message: "invalid value `x` for `visible-columns`; the line is skipped"
                    ),
                    ConfigIssue(
                        line: 4, section: "layout",
                        message: "invalid value `wide` for `outer-gap`; the line is skipped"
                    ),
                ],
            "a bad int keeps 2 and reports its line, and a second bad int is reported too"
        )
        check(
            near(badInt.config.innerGap, 5) && near(badInt.config.outerGap, Config().outerGap),
            "the line after a bad int still applies"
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

        let badSidebar = Config.parse("[overview]\nsidebar-background = \"nope\"")
        check(
            badSidebar.config.overviewSidebarBackground == Config().overviewSidebarBackground
                && badSidebar.issues == [ConfigIssue(
                    line: 2, section: "overview",
                    message: "`sidebar-background` = `nope` is not a #rrggbb or #rrggbbaa color; the key keeps its default"
                )],
            "an invalid [overview] sidebar-background is reported and reset to the default"
        )

        let gone = Config.parse("[capture]\nframe-interval-ms = 40\nidle-frame-interval-ms = 20")
        check(
            gone.issues.map(\.description) == ["line 3, [capture]: unknown key `idle-frame-interval-ms` in [capture]"]
                && gone.config.captureFrameIntervalMs == 40,
            "the removed idle-frame-interval-ms is refused by name, and frame-interval-ms keeps the file's value"
        )

        let hinted = configIssues("[layout]\nduration-ms = 100")
        check(
            hinted.map(\.message) == ["unknown key `duration-ms` in [layout]; the key belongs to [animation]"],
            "an unknown key names the one section that knows it"
        )

        let unhinted = configIssues("[overview]\ncolour = \"red\"")
        check(
            unhinted.map(\.message) == ["unknown key `colour` in [overview]"],
            "an unknown key no section knows carries no hint"
        )

        let malformed = configIssues("[panel]\nnonsense")
        check(
            malformed.map(\.message) == ["cannot parse `nonsense` as `key = value`"],
            "a malformed line is reported and skipped"
        )

        let misnamed = configIssues("[panel.app.]\nbundle-identifier = \"x\"")
        check(
            misnamed.map(\.line) == [1]
                && misnamed.allSatisfy { $0.message.hasPrefix("wrongly named section [panel.app.]: a section name has no empty part") },
            "a section whose name has an empty part is reported and skipped"
        )

        let missing = try? Config.load(path: "/tmp/u6-missing-\(UUID().uuidString)/config.toml")
        check(
            missing?.config == Config() && missing?.sections.isEmpty == true && missing?.issues.isEmpty == true,
            "a missing file is every default, no section and no issue"
        )
        let unreadable = ConfigLoad.open("/tmp")
        check(
            unreadable.config == Config() && unreadable.issues.count == 1
                && unreadable.issues[0].message.hasPrefix("cannot read the config file: ")
                && unreadable.issues[0].message.hasSuffix("; using defaults"),
            "a file that cannot be read is the defaults with the reason as the file's one issue"
        )
        let absent = ConfigLoad.open("/tmp/u9-missing-\(UUID().uuidString)/config.toml")
        check(absent.config == Config() && absent.issues.isEmpty && absent.sections.isEmpty,
              "a missing file opens as the defaults")

    }

    mutating func configCommentAfterAQuotedValueKeepsTheValue() {
        let commented = Config.parse(
            "[overview]\nsidebar-background = \"#1a2b3c\" # dark\n"
                + "[binds]\ncmd+q = none # quit\n"
        )
        check(
            commented.config.overviewSidebarBackground == "#1a2b3c" && commented.issues.isEmpty,
            "a comment after a quoted value is not part of the value (\(commented.issues.map(\.message)))"
        )
        check(
            commented.sections["binds"] == ["cmd+q": "none"],
            "a comment after a binding's command is not part of the command (got \(commented.sections["binds"] ?? [:]))"
        )
        let hashed = Config.parse("[overview]\nsidebar-background = \"#1a2b3c\"\n")
        check(
            hashed.config.overviewSidebarBackground == "#1a2b3c" && hashed.issues.isEmpty,
            "a '#' inside the quotes stays in the value"
        )
    }

    mutating func configHeaderCommentKeepsTheSection() {
        let commented = Config.parse("[layout] # gaps\ninner-gap = 20\n")
        check(
            near(commented.config.innerGap, 20) && commented.issues.isEmpty,
            "a comment after a section header leaves the section's keys in force"
        )
        let broken = Config.parse("[layout # gaps\ninner-gap = 20\n")
        check(
            near(broken.config.innerGap, Config().innerGap) && broken.issues.count == 1
                && broken.issues[0].line == 1,
            "a header that never closes is still reported on its line"
        )
    }

    mutating func configBracketInsideAHeaderComment() {
        let commented = Config.parse("[layout] # [0..100]\ninner-gap = 20\n")
        check(
            near(commented.config.innerGap, 20) && commented.issues.isEmpty && commented.sections.isEmpty,
            "a bracket inside a header's comment leaves the section's keys in force (gap \(commented.config.innerGap), sections \(commented.sections.keys.sorted()), issues \(commented.issues.map(\.message)))"
        )
        let silent = Config.parse("[layout] # [note]\ninner-gap = 20\n")
        check(
            near(silent.config.innerGap, 20) && silent.issues.isEmpty,
            "a bracket inside a header's comment is not taken for the header's (gap \(silent.config.innerGap), sections \(silent.sections.keys.sorted()), issues \(silent.issues.map(\.message)))"
        )
    }

    mutating func configQuotedKeyHoldsAnEqualsSign() {
        let quoted = Config.parse("[border.corner-radius-overrides]\n\"A=B\" = 12\n")
        check(
            quoted.config.border.cornerRadiusOverrides == ["A=B": 12] && quoted.issues.isEmpty,
            "a quoted key keeps an equals sign inside it (overrides \(quoted.config.border.cornerRadiusOverrides), issues \(quoted.issues.map(\.message)))"
        )
        let single = Config.parse("[border.corner-radius-overrides]\n'A=B' = 12\n")
        check(
            single.config.border.cornerRadiusOverrides == ["A=B": 12] && single.issues.isEmpty,
            "a single-quoted key keeps an equals sign inside it (overrides \(single.config.border.cornerRadiusOverrides), issues \(single.issues.map(\.message)))"
        )
        let apostrophe = Config.parse("[border]\ndon't = 12\ncorner-radius = 8\n")
        check(
            near(apostrophe.config.border.cornerRadius, 8)
                && apostrophe.issues.map(\.message) == ["unknown key `don't` in [border]"],
            "an apostrophe inside an unquoted key is part of the key (radius \(apostrophe.config.border.cornerRadius), issues \(apostrophe.issues.map(\.message)))"
        )
    }

    mutating func statusCarriesTheConfigIssues() {
        let issues = (1...25).reversed().map { ConfigIssue(line: $0, section: "root", message: "issue \($0)") }
        let report = ConfigIssueReport(issues)
        check(
            report.count == 25 && report.lines == (1...20).map { "line \($0), [root]: issue \($0)" },
            "the status report counts every issue and carries the first 20 in file order"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        let json = engine.statusJSON(configIssues: report)
        let decoded = json.data(using: .utf8).flatMap { try? JSONDecoder().decode(Engine.Status.self, from: $0) }
        check(
            decoded?.configIssues == report && json.contains("\"configIssues\""),
            "status carries the report under configIssues"
        )
        check(
            !engine.statusJSON().contains("configIssues"),
            "a status without a report omits the key"
        )
    }

    mutating func unclaimedSectionsAreReportedOnce() {
        let installed = ["caps-overlay", "controller-mode", "wallpaper"]
        let load = Config.parse("[tabs]\nwidth = 3\nside = \"left\"\n\n[plugin.wallpaper]\ndirectory = \"/x\"")
        let claimed = load.unclaimedSections(plugins: installed)
        check(
            claimed.map(\.description) == ["line 1, [tabs]: section [tabs] belongs to no installed plugin"],
            "a section no core section and no installed plugin claims is reported once, with its header line"
        )
        check(
            Config.parse("[plugin.tabs]\nwidth = 3").unclaimedSections(plugins: ["tabs"]).isEmpty
                && Config.parse("[binds]\ncmd+q = none").unclaimedSections(plugins: []).isEmpty
                && Config.parse("[panel.app.x]\nbundle-identifier = \"x\"").unclaimedSections(plugins: ["panel"]).isEmpty,
            "an installed plugin claims its section, [binds] is claimed without a plugin, and a plugin's alias is claimed with it"
        )
        let orphan = Config.parse("[panel]\n[panel.app.x]").unclaimedSections(plugins: [])
        check(
            orphan.map(\.description) == ["line 1, [panel]: section [panel] belongs to no installed plugin",
                                          "line 2, [panel.app.x]: section [panel.app.x] belongs to no installed plugin"],
            "without the panel plugin, [panel] and its tables are sections no installed plugin claims"
        )
        aliasTests()
        let grouped = Config.parse("[plugin.tabs.width]\nvalue = 1")
        check(
            grouped.unclaimedSections(plugins: ["tabs"]).isEmpty
                && grouped.unclaimedSections(plugins: ["zen"]).map(\.message)
                    == ["section [plugin.tabs.width] belongs to no installed plugin"],
            "a table under an installed plugin's section is the plugin's; under another plugin's it is reported"
        )
        let cursor = load.settings(for: "wallpaper")
        _ = cursor.string("directory", default: "")
        check(
            cursor.report.isEmpty,
            "a plugin that reads every key of its section reports nothing"
        )
        let typo = Config.parse("[plugin.wallpaper]\ndirectory = \"/x\"\nmaximum-scale = 4\ncolour = \"red\"")
        let unread = typo.settings(for: "wallpaper")
        _ = unread.string("directory", default: "")
        check(
            unread.report.map(\.description) == [
                "line 3, [plugin.wallpaper]: key `maximum-scale` was not read; the key belongs to [overview]",
                "line 4, [plugin.wallpaper]: key `colour` was not read",
            ],
            "keys of a plugin section that the plugin never reads are reported with their lines, and a key one core section owns names it"
        )
        let nested = Config.parse(
            "[plugin.wallpaper]\ndirectory = \"/x\"\n[plugin.wallpaper.screen.2]\ndirectory = \"/b\"\n"
            + "[plugin.wallpaper.screen.1]\ndirectory = \"/a\"\ncolour = \"red\"\n[plugin.wallpaper.mask]\nblur = \"2\"\n"
            + "[plugin.wallpaper.frame]\nblur = \"3\""
        )
        let screens = nested.settings(for: "wallpaper")
        _ = screens.string("directory", default: "")
        let tables = screens.tables(under: "screen")
        check(
            tables.map(\.name) == ["plugin.wallpaper.screen.2", "plugin.wallpaper.screen.1"]
                && screens.tables(under: "mask").map(\.name) == ["plugin.wallpaper.mask"],
            "the tables under a plugin's section come in file order, not in the order of their names"
        )
        _ = tables.last?.string("directory", default: "")
        check(
            tables.last?.unread == ["colour"] && tables.first?.unread == ["directory"] && screens.unread.isEmpty
                && screens.tables(under: "screen").count == 2,
            "a table has its own read and unread keys, and asking again answers the same tables"
        )
        check(
            screens.report.map(\.description) == [
                "line 4, [plugin.wallpaper.screen.2]: key `directory` was not read",
                "line 7, [plugin.wallpaper.screen.1]: key `colour` was not read",
                "line 9, [plugin.wallpaper.mask]: key `blur` was not read",
                "line 10, [plugin.wallpaper.frame]: table [plugin.wallpaper.frame] was not read",
            ],
            "a table the plugin asked for reports the keys it did not read; a table it never asks for is one line at its header"
        )
        check(nested.unclaimedSections(plugins: ["wallpaper"]).isEmpty, "every table under a plugin's section is claimed by it")

        let named = Config.parse(
            "[plugin.wallpaper]\ndirectory = \"/x\"\n[plugin.wallpaper.screen]\n[plugin.wallpaper.screen.1]\ndirectory = \"/a\"\n"
                + "[plugin.wallpaper.screen.left]\ndirectory = \"/l\"\n[plugin.wallpaper.screen.1.fade]\ntime = \"2\""
        )
        let namedScreens = named.settings(for: "wallpaper")
        _ = namedScreens.string("directory", default: "")
        let entries = namedScreens.tables(under: "screen")
        let fades = entries.count == 3 ? entries[1].tables(under: "screen") : []
        _ = fades.first?.string("time", default: "")
        check(
            entries.map(\.name) == ["plugin.wallpaper.screen", "plugin.wallpaper.screen.1", "plugin.wallpaper.screen.left"]
                && entries.map { $0.string("directory", default: "") } == ["", "/a", "/l"]
                && entries.map { $0.tables(under: "screen").count } == [0, 1, 0] && fades.map(\.name) == ["plugin.wallpaper.screen.1.fade"],
            "a file that names a table above its entries leaves the entries tables of the section, in file order; a table under an entry stays its"
        )
        check(
            namedScreens.report.isEmpty && named.unclaimedSections(plugins: ["wallpaper"]).isEmpty,
            "and every section of that file is read and claimed: \(namedScreens.report.map(\.description))"
        )
    }

    /// `[panel]` is the panel's section under its alias: a file written before the plugin read
    /// its own section reads the same as the canonical one, a part named both ways is one
    /// issue, and the report spells a section as the file did.
    mutating func aliasTests() {
        let old = Config.parse(
            "[panel]\nwidth = 300\n[panel.app.vivaldi]\nowner-name = \"Vivaldi\"\n[panel.app.kitty]\ntitle-contains = \"overflow-panel\"")
        let canonical = Config.parse(
            "[plugin.panel]\nwidth = 300\n[plugin.panel.app.1]\nowner-name = \"Vivaldi\"\n[plugin.panel.app.2]\ntitle-contains = \"overflow-panel\"")
        func read(_ load: ConfigLoad) -> (Double, Int, [String], [String], [String]) {
            let settings = load.settings(for: "panel")
            let tables = settings.tables(under: "app")
            return (settings.double("width", default: 0), tables.count, tables.map { $0.string("owner-name", default: "") },
                    tables.map { $0.string("title-contains", default: "") }, settings.report.map(\.description))
        }
        let alike = read(old)
        check(
            alike == read(canonical) && alike.0 == 300 && alike.1 == 2
                && alike.2 == ["Vivaldi", ""] && alike.3 == ["", "overflow-panel"] && alike.4.isEmpty,
            "a file with [panel] and one with [plugin.panel] read the same: the keys, the tables in file order, nothing unread"
        )
        check(
            old.issuesWithPlugins(linked: ["panel"], settings: []).isEmpty,
            "a file in the old spelling has no issue while the panel is linked"
        )

        let both = Config.parse(
            "[panel]\nwidth = 300\n[panel.app.vivaldi]\nowner-name = \"Vivaldi\"\n\n[plugin.panel]\nwidth = 400")
        check(
            both.issuesWithPlugins(linked: ["panel"], settings: []).map(\.description)
                == ["line 1, [panel]: section [panel] is another name of [plugin.panel]; the file names both"],
            "a part the file names both ways is one issue, at the alias's line"
        )
        check(read(both).0 == 400 && read(both).1 == 1, "and the part is read as the plugin's own name wrote it")

        let typed = Config.parse("[panel]\nwidth = 100\n[panel.app.vivaldi]\nowner-name = \"Vivaldi\"\ntitle-contains = \"only a title\"")
        let typedSettings = typed.settings(for: "panel")
        _ = typedSettings.double("width", default: 0, in: 160...4096)
        _ = typedSettings.tables(under: "app").first?.string("owner-name", default: "")
        check(
            typedSettings.report.map(\.description)
                == ["line 2, [panel]: `width` = 100 is outside 160...4096; the key keeps its default",
                    "line 5, [panel.app.vivaldi]: key `title-contains` was not read"],
            "an issue of a section read through the alias spells the section as the file did"
        )
        check(
            typed.issuesWithPlugins(linked: [], settings: []).map(\.description)
                == ["line 1, [panel]: section [panel] belongs to no installed plugin",
                    "line 3, [panel.app.vivaldi]: section [panel.app.vivaldi] belongs to no installed plugin"],
            "without the panel plugin the alias does not apply: both sections are unclaimed"
        )
    }

    mutating func fixtureConfigIsReportedLineByLine() {
        let load = Config.parse(SelfTest.fixtureConfig)
        let issues = ConfigIssueReport.ordered(
            load.issues + load.unclaimedSections(plugins: ["caps-overlay", "controller-mode", "wallpaper"])
        )
        check(
            issues.map(\.description) == [
                "line 4, [animation]: invalid value `slow` for `duration-ms`; the line is skipped",
                "line 7, [layout]: unknown key `duration-ms` in [layout]; the key belongs to [animation]",
                "line 11, [capture]: unknown key `idle-frame-interval-ms` in [capture]",
                "line 13, [panel]: section [panel] belongs to no installed plugin",
                "line 14, [panel]: cannot parse `nonsense` as `key = value`",
                "line 17, [panel.app.x]: section [panel.app.x] belongs to no installed plugin",
                "line 20, [tabs]: section [tabs] belongs to no installed plugin",
            ],
            "the fixture config yields exactly its expected issues from core, in file order"
        )
        let caps = load.settings(for: "caps-overlay")
        _ = caps.bool("enabled", default: true)
        check(
            caps.report.map(\.description) == ["line 25, [plugin.caps-overlay]: key `colour` was not read"],
            "a plugin section core does not judge is judged by its plugin: the key the plugin never reads is reported at its line"
        )
        check(
            load.config.visibleColumns == 3
                && load.config.animationDurationMs == Config().animationDurationMs
                && load.config.captureFrameIntervalMs == 40
                && load.settings(for: "panel").tables(under: "app").first?.string("bundle-identifier", default: "") == "y"
                && load.sections["plugin.caps-overlay"] == ["enabled": "false", "colour": "\"red\""]
                && load.sections["plugin.wallpaper"] == ["directory": "\"~/Pictures\""],
            "every other line of the fixture applies: the good key, the app subsection as the panel's table, the plugin sections as written"
        )
    }
}
