import Foundation
import WmCore

package final class PluginHolds {
    package init() {}
    struct Entry {
        package let owner: String
        let spec: PluginHoldSpec
    }

    private var entry: Entry?

    @discardableResult package func add(_ spec: PluginHoldSpec, owner: String) -> Bool {
        if let first = entry {
            refusePluginRegistration(
                "plugin \(owner): hold \(KeyNames.name(of: spec.keyCode)) refused: plugin \(first.owner) "
                    + "registered it first"
            )
            return false
        }
        entry = Entry(owner: owner, spec: spec)
        return true
    }

    /// Ends the hold when `owner` registered it; true when it did.
    @discardableResult func remove(owner: String) -> Bool {
        guard let current = entry, current.owner == owner else { return false }
        entry = nil
        return true
    }

    package var spec: PluginHoldSpec? {
        entry?.spec
    }
}
