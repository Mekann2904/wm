import Foundation

/// One discovered application bundle.
struct AppEntry {
    let name: String
    let path: String
    let bundleIdentifier: String
    /// Case/diacritic/width-folded copy of `name` used for matching. Width
    /// folding lets half-width Latin input match full-width katakana names.
    let searchableName: String

    init(name: String, path: String, bundleIdentifier: String) {
        self.name = name
        self.path = path
        self.bundleIdentifier = bundleIdentifier
        self.searchableName = Self.fold(name)
    }

    static func fold(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
    }
}

/// Application discovery and filtering, kept free of AppKit so the logic can
/// be exercised by `--self-test` without a window server connection.
enum LauncherStore {
    /// Scan order defines preference when several roots carry the same bundle
    /// identifier: user applications override system ones.
    static func standardRootPaths() -> [String] {
        ["/Applications", "/System/Applications", "\(NSHomeDirectory())/Applications"]
    }

    static func scan(rootPaths: [String], fileManager: FileManager = .default) -> [AppEntry] {
        var seenBundleIdentifiers = Set<String>()
        var entries: [AppEntry] = []

        func visit(_ directory: String, depth: Int) {
            guard
                let children = try? fileManager.contentsOfDirectory(atPath: directory)
            else { return }

            for child in children.sorted() {
                let path = (directory as NSString).appendingPathComponent(child)
                var isDirectory: ObjCBool = false
                guard
                    fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                    isDirectory.boolValue
                else { continue }

                // Only .app bundles at the top level and one level down
                // (/Applications/Utilities/Terminal.app and friends).
                if child.hasSuffix(".app") {
                    let entry = makeEntry(path: path)
                    let key = entry.bundleIdentifier.isEmpty ? path : entry.bundleIdentifier
                    guard !seenBundleIdentifiers.contains(key) else { continue }
                    seenBundleIdentifiers.insert(key)
                    entries.append(entry)
                } else if depth == 0 {
                    visit(path, depth: depth + 1)
                }
            }
        }

        for root in rootPaths {
            visit(root, depth: 0)
        }

        return entries.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func makeEntry(path: String) -> AppEntry {
        let plistPath = (path as NSString).appendingPathComponent("Contents/Info.plist")
        let plist = NSDictionary(contentsOfFile: plistPath)

        let displayName = plist?["CFBundleDisplayName"] as? String
        let bundleName = plist?["CFBundleName"] as? String
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension

        let name =
            if let displayName, !displayName.isEmpty {
                displayName
            } else if let bundleName, !bundleName.isEmpty {
                bundleName
            } else {
                fileName
            }

        let bundleIdentifier = (plist?["CFBundleIdentifier"] as? String) ?? ""
        return AppEntry(name: name, path: path, bundleIdentifier: bundleIdentifier)
    }

    static func filter(_ entries: [AppEntry], rawQuery: String) -> [AppEntry] {
        let query = AppEntry.fold(rawQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }

        var scored: [(score: Int, entry: AppEntry)] = []
        for entry in entries {
            if let score = fuzzyScore(text: entry.searchableName, query: query) {
                scored.append((score, entry))
            }
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }.map(\.entry)
    }

    /// Subsequence match with bonuses for prefix, word-start and consecutive
    /// hits. Returns nil when `query` is not a subsequence of `text`.
    /// Both arguments must already be folded via `AppEntry.fold`.
    static func fuzzyScore(text: String, query: String) -> Int? {
        if query.isEmpty { return 0 }

        let characters = Array(text)
        let queryCharacters = Array(query)
        var score = 0
        var matched = 0
        var previousMatchIndex = -2
        var previousWasMatch = false

        for (index, character) in characters.enumerated() {
            guard matched < queryCharacters.count else { break }
            let isWordStart = index == 0 || isSeparator(characters[index - 1])

            if character == queryCharacters[matched] {
                var points = 1
                if index == 0 { points += 12 } // prefix match
                if isWordStart && !previousWasMatch { points += 6 } // word-start match
                if previousMatchIndex == index - 1 { points += 3 } // consecutive match
                score += points
                previousMatchIndex = index
                previousWasMatch = true
                matched += 1
            } else {
                previousWasMatch = false
            }
        }

        guard matched == queryCharacters.count else { return nil }
        // Prefer shorter names so "kit" ranks Kitty above Kitchen Planner.
        score -= characters.count / 8
        return score
    }

    private static func isSeparator(_ character: Character) -> Bool {
        switch character {
        case " ", "-", "_", ".", "/", "(", "　": true
        default: false
        }
    }
}
