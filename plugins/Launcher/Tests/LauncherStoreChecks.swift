@testable import Launcher
import Foundation

enum LauncherStoreSelfTest {
    static func run() -> Int32 {
        var failures = 0

        func check(_ condition: Bool, _ label: String) {
            if condition {
                print("[PASS] \(label)")
            } else {
                failures += 1
                print("[FAIL] \(label)")
            }
        }

        let fileManager = FileManager.default
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("mac-launcher-selftest-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(atPath: root) }
        let userApps = root + "/user/Applications"
        let systemApps = root + "/system/Applications"

        @discardableResult
        func makeBundle(
            _ directory: String,
            name fileName: String,
            displayName: String? = nil,
            bundleName: String? = nil,
            bundleIdentifier: String? = nil,
            nested: String? = nil
        ) -> String {
            let directory = nested.map { directory + "/" + $0 } ?? directory
            let contents = directory + "/\(fileName).app/Contents"
            try? fileManager.createDirectory(atPath: contents, withIntermediateDirectories: true)
            let info = NSMutableDictionary()
            if let displayName { info["CFBundleDisplayName"] = displayName }
            if let bundleName { info["CFBundleName"] = bundleName }
            info["CFBundleIdentifier"] = bundleIdentifier ?? "test.\(fileName)"
            info.write(toFile: contents + "/Info.plist", atomically: true)
            return directory + "/\(fileName).app"
        }

        let kittyPath = makeBundle(userApps, name: "Kitty", bundleIdentifier: "io.kitty")
        makeBundle(systemApps, name: "Kitty (old)", bundleIdentifier: "io.kitty") // duplicate id
        makeBundle(userApps, name: "Fallback", bundleName: "archive")
        let terminalPath = makeBundle(systemApps, name: "Terminal", nested: "Utilities")
        makeBundle(systemApps, name: "Notes", displayName: "メモ", bundleIdentifier: nil)
        makeBundle(userApps, name: "NoPlist", displayName: nil, bundleName: nil, bundleIdentifier: nil)
        // Remove Info.plist from NoPlist so it falls back to the file name.
        try? fileManager.removeItem(atPath: userApps + "/NoPlist.app/Contents/Info.plist")

        let entries = LauncherStore.scan(rootPaths: [userApps, systemApps], fileManager: fileManager)
        let names = entries.map(\.name)
        let paths = entries.map(\.path)

        check(names.contains("archive"), "CFBundleName wins over file name when display name is absent")
        check(!fileManager.fileExists(atPath: userApps + "/NoPlist.app/Contents/Info.plist"), "fallback fixture has no plist")
        // Nested bundles are discovered.
        check(paths.contains(terminalPath), "scan finds nested Utilities bundle")
        // Earlier roots win on duplicate bundle identifiers.
        let kittyEntries = entries.filter { $0.bundleIdentifier == "io.kitty" }
        check(kittyEntries.count == 1 && kittyEntries.first?.path == kittyPath, "scan dedupes by bundle identifier preferring earlier roots")
        // Display name wins over file name, and Japanese names survive.
        check(entries.first { $0.name == "メモ" } != nil, "CFBundleDisplayName takes priority")
        // Missing plist falls back to the bundle file name.
        check(entries.first { $0.path.hasSuffix("NoPlist.app") }?.name == "NoPlist", "file name fallback without Info.plist")
        // Case-insensitive sorting.
        check(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "entries sorted case-insensitively")

        // Empty query shows everything.
        check(LauncherStore.filter(entries, rawQuery: "").count == entries.count, "empty query lists all apps")
        check(LauncherStore.filter(entries, rawQuery: " \n").count == entries.count, "blank query preserves all apps")
        // Subsequence filtering.
        let filtered = LauncherStore.filter(entries, rawQuery: "ter")
        check(filtered.first?.path == terminalPath, "query 'ter' ranks Terminal first")
        check(LauncherStore.filter(entries, rawQuery: "zzz").isEmpty, "non-matching query returns empty")
        // Width-insensitive matching for Japanese environments.
        check(LauncherStore.filter(entries, rawQuery: "ﾒ").contains { $0.name == "メモ" }, "kana names match after width folding")
        // Prefix beats infix.
        let prefixScore = LauncherStore.fuzzyScore(text: "kitty", query: "k")
        let infixScore = LauncherStore.fuzzyScore(text: "akitty", query: "k")
        check(prefixScore! > infixScore!, "prefix match scores higher than infix")

        return Int32(failures)
    }
}
