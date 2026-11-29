import Foundation

enum LauncherArguments {
    static func resolve(
        _ argument: String,
        noMatch: String,
        sockets: (URL, String) -> [String]
    ) -> [String] {
        var resolved: [String] = []
        for word in words(argument) {
            guard let socket = placeholder(word) else {
                resolved.append(word)
                continue
            }
            guard let newest = sockets(socket.directory, socket.pattern).first else {
                return words(noMatch)
            }
            resolved.append("unix:\(newest)")
        }
        return resolved
    }

    static func recentSockets(directory: URL, pattern: String) -> [String] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { matches(pattern, $0.lastPathComponent) }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
            .map(\.path)
    }

    static func workingDirectory(_ home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home, isDirectory: true)
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func placeholder(_ word: String) -> (directory: URL, pattern: String)? {
        guard word.hasPrefix("unix:") else { return nil }
        let path = String(word.dropFirst("unix:".count))
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let directory = String(path[path.startIndex..<slash])
        let pattern = String(path[path.index(after: slash)...])
        guard !directory.isEmpty, !pattern.isEmpty else { return nil }
        return (URL(fileURLWithPath: directory, isDirectory: true), pattern)
    }

    private static func matches(_ pattern: String, _ name: String) -> Bool {
        guard let star = pattern.firstIndex(of: "*") else { return name == pattern }
        let prefix = String(pattern[pattern.startIndex..<star])
        let suffix = String(pattern[pattern.index(after: star)...])
        return name.hasPrefix(prefix) && name.hasSuffix(suffix)
            && name.count >= prefix.count + suffix.count
    }
}
