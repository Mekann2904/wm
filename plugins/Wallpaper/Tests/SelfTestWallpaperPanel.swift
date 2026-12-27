@testable import Wallpaper
import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let benches: [PluginBench] = [
        PluginBench("--bench-wallpaper-row", BenchWallpaperRow.run)
    ]

    public static let selfTests: [SelfTestSuite] = [
        { test in wallpaperPanelRules(&test) },
        { test in wallpaperEmptyListingRules(&test) },
        { test in wallpaperThumbnailStoreRules(&test) },
        { test in wallpaperSettingsRules(&test) },
    ]
}

func wallpaperSettingsRules(_ test: inout SelfTest) {
    test.check(
        WallpaperSettings(PluginSettings.fixture([:], plugin: "wallpaper")).directory.isEmpty,
        "without a plugin.wallpaper section the picker is disabled"
    )
    let configured = PluginSettings.fixture(["directory": "\"/nix/store/wallpapers\""], plugin: "wallpaper")
    test.check(
        WallpaperSettings(configured).directory == "/nix/store/wallpapers" && configured.unread.isEmpty,
        "a plugin.wallpaper section gives the picker its directory and leaves no key unread"
    )
    test.check(
        WallpaperSettings(PluginSettings.fixture(["directory": "\"~/Pictures/walls\""], plugin: "wallpaper")).directory
            == "~/Pictures/walls",
        "a tilde directory is accepted"
    )
    let relative = PluginSettings.fixture(["directory": "\"pictures\"", "extra": "1"], plugin: "wallpaper")
    test.check(
        WallpaperSettings(relative).directory.isEmpty
            && relative.issues.map(\.message)
                == ["= `pictures` is not an absolute path or a ~ path; the plugin keeps its default"]
            && relative.unread == ["extra"],
        "a relative directory costs the plugin its default and is reported; a key the plugin never reads is unread"
    )
}

func wallpaperPanelRules(_ test: inout SelfTest) {
    let workArea = Box(x: 100, y: 20, width: 1000, height: 800)
    let full = WallpaperPanelController.panelFrame(
        workArea: workArea,
        outerGap: 8,
        width: 260,
        height: 100_000
    )
    test.check(
        test.near(full.x, 108) && test.near(full.y, 28) && test.near(full.width, 260) && test.near(full.height, 784),
        "picker frame anchors at the work area's left edge and fills the inset height"
    )
    let short = WallpaperPanelController.panelFrame(
        workArea: workArea,
        outerGap: 8,
        width: 260,
        height: 300
    )
    test.check(
        test.near(short.y, 28) && test.near(short.height, 300),
        "short content keeps the top-anchored position (list grows downward)"
    )
    let degenerate = WallpaperPanelController.panelFrame(
        workArea: workArea,
        outerGap: 0,
        width: 260,
        height: 300
    )
    test.check(
        test.near(degenerate.x, 100) && test.near(degenerate.y, 20) && test.near(degenerate.height, 300),
        "gapless configs anchor at the work area's raw left edge"
    )

    test.check(
        WallpaperPanelController.imageFileNames(
            from: ["b.png", "a.jpg", "c.txt", ".hidden.png", "d.PNG", "e.jpeg", ""]
        ) == ["a.jpg", "b.png", "d.PNG", "e.jpeg"],
        "listing keeps image files only and sorts naturally (dotfiles and non-images skipped)"
    )
    test.check(
        WallpaperPanelController.imageFileNames(
            from: ["00-pond_shed.png", "01-wallpaper.jpg", "2-late.png"]
        ) == ["00-pond_shed.png", "01-wallpaper.jpg", "2-late.png"],
        "generator's zero-padded prefixes keep the configured order"
    )

    test.check(
        test.near(
            WallpaperPanelView.clampedScrollOffset(
                offset: -10, contentHeight: 300, viewHeight: 400
            ),
            0
        ),
        "a fitting list pins at the top regardless of wheel input"
    )
    test.check(
        test.near(
            WallpaperPanelView.clampedScrollOffset(
                offset: -10, contentHeight: 1000, viewHeight: 400
            ),
            0
        ),
        "negative scroll offsets clamp to the top"
    )
    test.check(
        test.near(
            WallpaperPanelView.clampedScrollOffset(
                offset: 700, contentHeight: 1000, viewHeight: 400
            ),
            600
        ),
        "scroll offsets clamp to content minus view height"
    )

    let width: CGFloat = 300
    let rowHeight = WallpaperPanelView.rowHeight
    test.check(
        WallpaperPanelView.rowIndex(
            at: CGPoint(x: 0, y: WallpaperPanelView.padding + 1),
            viewWidth: width,
            offset: 0,
            entryCount: 3
        ) == 0
            && WallpaperPanelView.rowIndex(
                at: CGPoint(
                    x: 299,
                    y: WallpaperPanelView.padding + WallpaperPanelView.thumbnailHeight - 5
                ),
                viewWidth: width,
                offset: 0,
                entryCount: 3
            ) == 0,
        "the whole first card (full width) is one hit target"
    )
    test.check(
        WallpaperPanelView.rowIndex(
            at: CGPoint(x: 130, y: WallpaperPanelView.padding - 1),
            viewWidth: width,
            offset: 0,
            entryCount: 3
        ) == nil,
        "the top padding band is not a hit target"
    )
    test.check(
        WallpaperPanelView.rowIndex(
            at: CGPoint(x: 130, y: -10),
            viewWidth: width,
            offset: rowHeight,
            entryCount: 3
        ) == 0,
        "the hit test accounts for the scroll offset"
    )

    test.check(
        WallpaperPanelController.sameWallpaper("/a/b.jpg", "/a/b.jpg"),
        "identical paths match"
    )
    test.check(
        !WallpaperPanelController.sameWallpaper("/a/b.jpg", "/a/c.jpg"),
        "same-named files in different directories do not match"
    )
    test.check(
        !WallpaperPanelController.sameWallpaper("/a/b.jpg", nil)
            && !WallpaperPanelController.sameWallpaper("", "/a/b.jpg"),
        "empty sides never match"
    )
    let temporary = NSTemporaryDirectory() + "/wallpaper-selftest-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(
        atPath: temporary,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(atPath: temporary) }
    let target = temporary + "/target.png"
    try? "x".write(toFile: target, atomically: true, encoding: .utf8)
    let link = temporary + "/00-target.png"
    try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    test.check(
        WallpaperPanelController.sameWallpaper(link, target),
        "symlinked listings resolve to the desktop picture's path"
    )
    // The current card is found when the entries or the current path change; a draw resolves
    // no path. (Dec 18: every card resolved both paths on every draw, two realpaths each.)
    let other = temporary + "/zz-other.png"
    try? "x".write(toFile: other, atomically: true, encoding: .utf8)
    let view = WallpaperPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
    view.update(
        entries: [WallpaperPanelController.Entry(url: URL(fileURLWithPath: target), path: target),
                  WallpaperPanelController.Entry(url: URL(fileURLWithPath: other), path: other)],
        border: Config.BorderConfig()
    )
    view.setCurrent(path: link)
    view.setThumbnail(path: other, image: NSImage(size: NSSize(width: 2, height: 1)))
    view.update(entries: [WallpaperPanelController.Entry(url: URL(fileURLWithPath: target), path: target)],
                border: Config.BorderConfig())
    test.check(view.thumbnails.isEmpty, "the view releases the thumbnail of an entry it no longer lists")
    view.update(
        entries: [WallpaperPanelController.Entry(url: URL(fileURLWithPath: target), path: target),
                  WallpaperPanelController.Entry(url: URL(fileURLWithPath: other), path: other)],
        border: Config.BorderConfig()
    )
    test.check(
        view.currentIndex == 0,
        "the current card is known from the entries and the current path, symlinks resolved (index \(String(describing: view.currentIndex)))"
    )
    view.setCurrent(path: other)
    test.check(view.currentIndex == 1, "the current card follows a change of the current path")
    view.setCurrent(path: nil)
    test.check(view.currentIndex == nil, "no current wallpaper marks no card")
    view.setCurrent(path: other)
    view.update(entries: [WallpaperPanelController.Entry(url: URL(fileURLWithPath: other), path: other)],
                border: Config.BorderConfig())
    test.check(view.currentIndex == 0, "the current card follows a change of the entries")

    let script = WallpaperPanelController.applyScriptArguments(
        path: "/nix/store/x/pond_shed.png"
    )
    test.check(
        script.last == "/nix/store/x/pond_shed.png",
        "the apply script passes the file as its only argument"
    )
    test.check(
        script.filter { $0 == "-e" }.count == 6,
        "the apply script keeps the helper's six AppleScript lines"
    )
    test.check(
        script.contains { $0.contains("System Events") }
            && script.contains { $0.contains("desktops") },
        "the apply script drives System Events over every desktop"
    )
}

func wallpaperEmptyListingRules(_ test: inout SelfTest) {
    let workArea = Box(x: 100, y: 20, width: 1000, height: 800)
    let empty = WallpaperPanelView.contentHeight(entryCount: 0)
    let frame = WallpaperPanelController.panelFrame(
        workArea: workArea,
        outerGap: 8,
        width: WallpaperPanelController.panelWidth,
        height: Double(empty)
    )
    test.check(
        test.near(frame.x, 108) && test.near(frame.y, 28)
            && test.near(frame.width, WallpaperPanelController.panelWidth),
        "an empty listing keeps the fixed-width drawer at the work area's left edge, top-anchored"
    )
    test.check(
        frame.height - Double(WallpaperPanelView.padding * 2) >= 11,
        "an empty listing stores a drawer with an 11 pt label line inside the padding "
            + "(height \(frame.height) pt)"
    )
}

func wallpaperThumbnailStoreRules(_ test: inout SelfTest) {
    // The picker keeps a thumbnail for as long as its file is listed and its listing stands: a
    // file that left the directory or a directory that changed released nothing (Dec 18).
    let store = ThumbnailStore()
    let first = store.beginListing(["/a", "/b"])
    let image = NSImage(size: NSSize(width: 2, height: 1))
    let thumbnail = ThumbnailStore.Thumbnail(modifiedAt: Date(timeIntervalSince1970: 1), image: image)
    let late = ThumbnailStore.Thumbnail(modifiedAt: Date(timeIntervalSince1970: 3), image: image)
    test.check(store.keep(thumbnail, for: "/a", generation: first), "the current listing accepts a thumbnail")
    test.check(store.keep(thumbnail, for: "/b", generation: first), "the current listing accepts a second path")
    test.check(Set(store.images.keys) == ["/a", "/b"], "fixture: two thumbnails are kept")
    let closing = store.beginListing(["/a"])
    test.check(Set(store.images.keys) == ["/a"], "a thumbnail of a file no longer listed is released")
    test.check(
        !store.keep(late, for: "/a", generation: first),
        "relisting the same path rejects a late decode from the previous listing"
    )
    store.close()
    test.check(
        !store.keep(late, for: "/a", generation: closing),
        "a thumbnail decoded for a listing that ended is not kept"
    )
    test.check(
        store.cached("/a", modifiedAt: Date(timeIntervalSince1970: 1)) != nil
            && store.cached("/a", modifiedAt: Date(timeIntervalSince1970: 9)) == nil,
        "a thumbnail answers for the modification date it was decoded from"
    )
}

enum BenchWallpaperRow {
    static func run(_ arguments: [String]) -> Int32 {
        var iterations = 2000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let pictures = "/System/Library/Desktop Pictures/"
        let listed = pictures + "Big Sur Coastline.madesktop"
        let current = pictures + "Big Sur Horizon.madesktop"
        let temporary = NSTemporaryDirectory() + "/wallpaper-bench-\(UUID().uuidString)"
        guard (try? FileManager.default.createDirectory(atPath: temporary, withIntermediateDirectories: true)) != nil,
            (try? "x".write(toFile: temporary + "/target.png", atomically: true, encoding: .utf8)) != nil,
            (try? FileManager.default.createSymbolicLink(
                atPath: temporary + "/00-target.png", withDestinationPath: temporary + "/target.png"
            )) != nil
        else {
            print("wallpaper-row: no fixture")
            return 1
        }
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }
        var rows: [Double] = [], links: [Double] = [], resolves: [Double] = []
        var matches = 0
        for index in 0..<(iterations + 200) {
            let rowStart = now()
            if WallpaperPanelController.sameWallpaper(listed, current) { matches += 1 }
            let linkStart = now()
            guard WallpaperPanelController.sameWallpaper(temporary + "/00-target.png", temporary + "/target.png") else {
                print("wallpaper-row: the symlinked row stopped matching")
                return 1
            }
            let resolveStart = now()
            let resolved = URL(fileURLWithPath: listed).resolvingSymlinksInPath().standardizedFileURL.path
            let resolveEnd = now()
            guard index >= 200 else { continue }
            rows.append(Double(linkStart - rowStart) / 1_000)
            links.append(Double(resolveStart - linkStart) / 1_000)
            resolves.append(Double(resolveEnd - resolveStart) / 1_000)
            if resolved.isEmpty { return 1 }
        }
        let depth = listed.split(separator: "/").count
        print(
            String(
                format: "wallpaper-row iterations=%d path-components=%d row=%.1fus symlink-row=%.1fus resolve-once=%.1fus mismatches=%d errors=0",
                iterations, depth, median(rows), median(links), median(resolves), matches
            )
        )
        return 0
    }
}
