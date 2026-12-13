import Foundation
import WmCore

package final class PluginTaps {
    package init() {}
    struct Entry {
        package let owner: String
        let spec: PluginTapSpec
    }

    private var entries: [Int: Entry] = [:]

    @discardableResult package func add(_ spec: PluginTapSpec, owner: String) -> Bool {
        guard (2...3).contains(spec.count) else {
            refusePluginRegistration(
                "plugin \(owner): option tap count \(spec.count) refused: tap counts are 2 or 3"
            )
            return false
        }
        if let first = entries[spec.count] {
            refusePluginRegistration(
                "plugin \(owner): option tap \(spec.count) refused: plugin \(first.owner) registered it first "
                + "(\(commandText(first.spec.request)))"
            )
            return false
        }
        entries[spec.count] = Entry(owner: owner, spec: spec)
        return true
    }

    /// Ends every tap `owner` registered; true when one was.
    @discardableResult func remove(owner: String) -> Bool {
        let before = entries.count
        entries = entries.filter { $0.value.owner != owner }
        return entries.count != before
    }

    package func request(count: Int) -> Ipc.Request? {
        guard let entry = entries[count], entry.spec.isEnabled() else { return nil }
        return entry.spec.request
    }

    private func commandText(_ request: Ipc.Request) -> String {
        ([request.command] + request.args).joined(separator: " ")
    }
}
