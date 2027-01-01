import Foundation

/// Single owner of the user's pin order. Quick-activation slots (F1..F12)
/// are derived from ONE ordering, so the F-labels drawn on rows and the app
/// a quick activation launches can never disagree — the previous code read
/// the label from global pin order but the launch target from the filtered
/// visible order, pointing F-keys at different apps mid-search.
struct PinModel {
    private static let storageKey = "pinnedApplicationPaths"
    private static let quickSlotCount = 12

    private(set) var order: [String]

    init(defaults: UserDefaults = .standard) {
        self.init(order: defaults.stringArray(forKey: Self.storageKey) ?? [])
    }

    /// Pure init for tests and previews.
    init(order: [String]) {
        var seen = Set<String>()
        self.order = order.filter { seen.insert($0).inserted }
    }

    func contains(_ path: String) -> Bool {
        order.contains(path)
    }

    /// The F-label shown on a row: F1..F12 in pin order, nil otherwise.
    func quickLabel(for path: String) -> String? {
        guard let ordinal = order.firstIndex(of: path), ordinal < Self.quickSlotCount else {
            return nil
        }
        return "F\(ordinal + 1)"
    }

    /// The app a quick slot activates, addressed by GLOBAL pin order but
    /// resolved against the currently visible entries.
    func quickTarget(slot: Int, visible: [AppEntry]) -> AppEntry? {
        guard order.indices.contains(slot), slot < Self.quickSlotCount else { return nil }
        let path = order[slot]
        return visible.first { $0.path == path }
    }

    mutating func toggle(_ path: String) {
        if let index = order.firstIndex(of: path) {
            order.remove(at: index)
        } else {
            order.append(path)
        }
    }

    mutating func move(_ path: String, delta: Int) {
        order = Self.movePinned(order, path: path, delta: delta)
    }

    /// Persists immediately: the launchd agent can be killed between events,
    /// and cfprefsd otherwise keeps the write only in memory.
    func persist(defaults: UserDefaults = .standard) {
        defaults.set(order, forKey: Self.storageKey)
        defaults.synchronize()
    }

    // MARK: Pure ordering helpers (testable)

    /// Walker pins desktop applications above the rest when no query is
    /// active. Pinned entries sort by pin order, non-pinned keep their scan
    /// order, and a non-empty query bypasses pinning entirely so fuzzy
    /// ranking is intact.
    func applyPinning(
        _ entries: [AppEntry],
        rawQuery: String
    ) -> [AppEntry] {
        guard rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return entries
        }
        let rank = Dictionary(
            uniqueKeysWithValues: order.enumerated().map { ($1, $0) }
        )
        return entries.enumerated()
            .sorted { lhs, rhs in
                switch (rank[lhs.element.path], rank[rhs.element.path]) {
                case (.none, .none): return lhs.offset < rhs.offset
                case (.some, .none): return true
                case (.none, .some): return false
                case (.some(let l), .some(let r)): return l < r
                }
            }
            .map(\.element)
    }

    /// Walker's pinup/pindown: swaps a pinned app with its neighbor in the
    /// pin order. Returns the input unchanged when `path` is not pinned or
    /// the move would fall outside the list.
    static func movePinned(_ order: [String], path: String, delta: Int) -> [String] {
        guard let index = order.firstIndex(of: path) else { return order }
        let target = index + delta
        guard target >= 0, target < order.count else { return order }
        var newOrder = order
        newOrder.swapAt(index, target)
        return newOrder
    }
}
