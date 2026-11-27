import Foundation

func recentKittySockets(directory: String = "/tmp") -> [String] {
    let directory = URL(fileURLWithPath: directory, isDirectory: true)
    let keys: Set<URLResourceKey> = [.contentModificationDateKey]
    let urls = (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles]
    )) ?? []
    return urls
        .filter { $0.lastPathComponent.hasPrefix("mykitty-") }
        .sorted {
            let lhs = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
        .map(\.path)
}
