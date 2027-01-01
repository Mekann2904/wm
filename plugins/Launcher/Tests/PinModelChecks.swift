@testable import Launcher
import Foundation

enum PinModelSelfTest {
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

        let a = AppEntry(name: "A", path: "/a.app", bundleIdentifier: "a")
        let b = AppEntry(name: "B", path: "/b.app", bundleIdentifier: "b")
        let c = AppEntry(name: "C", path: "/c.app", bundleIdentifier: "c")
        let all = [a, b, c]

        // Pinning.
        check(
            PinModel(order: [c.path, a.path]).applyPinning(all, rawQuery: "")
                .map(\.path) == [c.path, a.path, b.path],
            "pinned apps move to top in pin order"
        )
        check(
            PinModel(order: [a.path]).applyPinning([b, a], rawQuery: "b")
                .map(\.path) == [b.path, a.path],
            "pinning does not disturb query ranking"
        )

        // pinup / pindown.
        check(
            PinModel.movePinned([a.path, b.path], path: b.path, delta: -1)
                == [b.path, a.path],
            "pinup swaps with the previous pin"
        )
        check(
            PinModel.movePinned([a.path, b.path], path: a.path, delta: -1)
                == [a.path, b.path],
            "pinup at the top is a no-op"
        )
        check(
            PinModel.movePinned([a.path], path: b.path, delta: 1) == [a.path],
            "moving an unpinned app is a no-op"
        )

        // Quick slots address GLOBAL pin order (single source of truth for
        // both the F-labels and quick activation).
        var model = PinModel(order: [c.path, a.path])
        check(
            model.quickLabel(for: c.path) == "F1" && model.quickLabel(for: a.path) == "F2",
            "quick labels follow pin order"
        )
        check(
            model.quickLabel(for: b.path) == nil,
            "unpinned apps get no quick label"
        )
        // Visible order differs from pin order: F1 must still open C.
        check(
            model.quickTarget(slot: 0, visible: [b, a, c])?.path == c.path,
            "quick slots address global pin order, not visible order"
        )
        check(
            model.quickTarget(slot: 2, visible: [b, a, c]) == nil,
            "slots beyond the pin list are inert"
        )
        model = PinModel(order: (1...13).map { "/p\($0).app" })
        check(
            model.quickLabel(for: "/p13.app") == nil && model.quickLabel(for: "/p12.app") == "F12",
            "quick labels stop at F12"
        )

        let hidden = AppEntry(name: "13", path: "/p13.app", bundleIdentifier: "13")
        check(model.quickTarget(slot: 12, visible: [hidden]) == nil, "unlabelled pins cannot be quick activated")
        let suite = "wm-pin-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check(false, "the pin fixture can open isolated preferences")
            return Int32(failures)
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([c.path, a.path, c.path, b.path], forKey: "pinnedApplicationPaths")
        var restored = PinModel(defaults: defaults)
        check(restored.order == [c.path, a.path, b.path], "duplicate pins keep their first slot")
        check(restored.applyPinning(all, rawQuery: "").map(\.path) == [c.path, a.path, b.path],
              "duplicate persisted pins do not crash sorting")
        restored.toggle(a.path)
        restored.move(b.path, delta: -1)
        restored.persist(defaults: defaults)
        check(PinModel(defaults: defaults).order == [b.path, c.path], "pin edits survive a reload")
        return Int32(failures)
    }
}
