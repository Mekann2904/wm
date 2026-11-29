import Foundation

final class PluginPointers {
    struct Entry {
        let owner: String
        let spec: PluginPointerSpec
    }

    private var entry: Entry?

    @discardableResult func add(_ spec: PluginPointerSpec, owner: String) -> Bool {
        if let first = entry {
            refusePluginRegistration(
                "plugin \(owner): pointer refused: plugin \(first.owner) registered it first"
            )
            return false
        }
        entry = Entry(owner: owner, spec: spec)
        return true
    }

    var spec: PluginPointerSpec? {
        entry?.spec
    }
}
