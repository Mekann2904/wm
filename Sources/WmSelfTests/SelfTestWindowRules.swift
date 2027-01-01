import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func windowRuleIntake() {
        for entry in ["owner = bad", "action = bad"] {
            let malformed = Config.parse("[window.rule.bad]\napp-id = \"test\"\n" + entry
                + (entry.hasPrefix("owner") ? "\naction = \"ignore\"" : ""))
            check(malformed.issues.map(\.line) == [3] && malformed.config.windowRules.isEmpty,
                  "a malformed rule value has exactly one diagnostic: \(entry)")
        }
        let load = Config.parse("""
        [window.rule.preview]
        app-id = "example.editor"
        owner = "Editor"
        title-contains = "Preview"
        action = "float"

        [window.rule.editor]
        owner = "Editor"
        action = "tile"

        [window.rule.skip]
        owner = "Helper"
        action = "ignore"
        """)
        check(load.issues.isEmpty && load.unclaimedSections(plugins: []).isEmpty, "core claims window rules")
        let engine = Self.isolatedEngine(config: load.config)
        let frame = Box(x: 100_020, y: 40, width: 600, height: 400)
        func create(_ id: WindowId, _ owner: String, _ app: String) {
            engine.windowCreated(id, draft: NewWindowDraft(
                windowID: id, pid: 123, ownerName: owner, title: "File Preview",
                classification: .tiled, frame: frame, bundleIdentifier: app))
        }
        create(601, "Editor", "example.editor")
        create(602, "Editor", "other.editor")
        create(603, "Helper", "example.editor")
        check(engine.floatingAssignment(of: 601) != nil, "first matching rule wins in file order")
        check(engine.tiledAssignment(of: 602) != nil, "all selectors must match")
        check(engine.catalog.records[603] == nil, "ignore excludes a new window")
        engine.reloadConfig(Config())
        create(604, "Editor", "example.editor")
        check(engine.catalog.records[601]?.isFloating == true && engine.catalog.records[604]?.isTiled == true,
              "reload changes future admissions only")

        let platform = ScriptedPlatform()
        let catalog = WindowCatalog(platform: platform, rules: load.config.windowRules)
        let discovered = ["Editor", "Helper"].enumerated().map { index, owner in
            WindowRecord(windowID: WindowId(701 + index), pid: 123, ownerName: owner, title: "Document",
                         classification: .floatingTracked, frame: frame)
        }
        platform.readScan = { _, _ in
            .init(knownAtScanStart: [], seen: [701, 702], frameUpdates: [:], discovered: discovered,
                  observedAt: 1, offScreen: [], listed: [701, 702])
        }
        catalog.refresh()
        check(catalog.records[701]?.isTiled == true && catalog.records[702] == nil,
              "scan applies tile and ignore before placement")
        platform.readScan = { known, _ in
            .init(knownAtScanStart: known, seen: known, frameUpdates: [702: frame], discovered: [],
                  observedAt: 2, offScreen: [], listed: known)
        }
        catalog.refresh()
        check(!catalog.lastScanReportedChange, "an ignored window moving does not trigger layout")
        let moved = Box(x: 100_080, y: 40, width: 600, height: 400)
        catalog.records[701]?.frameObservedAt = 4
        platform.readScan = { known, _ in
            .init(knownAtScanStart: known, seen: known, frameUpdates: [701: moved], discovered: [],
                  observedAt: 3, offScreen: [], listed: known)
        }
        catalog.refresh()
        check(!catalog.lastScanReportedChange && catalog.records[701]?.frame == frame,
              "a stale frame does not trigger layout")
        platform.readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [701], frameUpdates: [:], discovered: [],
                  observedAt: 5, offScreen: [], listed: [701])
        }
        catalog.refresh()
        check(!catalog.lastScanReportedChange, "closing an ignored window does not trigger layout")
        platform.readScan = { known, _ in
            .init(knownAtScanStart: known, seen: known, frameUpdates: [701: moved], discovered: [],
                  observedAt: 6, offScreen: [], listed: known)
        }
        catalog.refresh()
        check(catalog.lastScanReportedChange && catalog.records[701]?.frame == moved,
              "a fresh frame still triggers layout")
        for body in ["action = \"ignore\"", "owner = \"X\"\ninvalid\naction = \"ignore\"",
                     "owner = \"X\"\nowner = \"Y\"\naction = \"ignore\"", "owner = \"X\"\naction = \"bad\"",
                     "owner = \"X\"\ntitle = \"typo\"\naction = \"ignore\"",
                     "owner = \"X\"\napp-id = \"\"\naction = \"ignore\""] {
            let invalid = Config.parse("[window.rule.bad]\n" + body)
            check(!invalid.issues.isEmpty && invalid.config.windowRules.isEmpty, "invalid rules never broaden a match")
        }
    }
}
