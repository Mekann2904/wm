import Foundation
import WmCore

enum ModelOp: Equatable, CustomStringConvertible {
    case insert(WindowId, Insertion?)
    case remove(WindowId)
    case move(WindowId, column: Int, slot: Int, dropArea: Bool)
    case prune
    case addGroup(firstColumn: Int, count: Int, group: GroupId)
    case resizeGroup(GroupId, horizontal: Bool, boundary: Int, delta: Double)
    case anchor(column: Int, direction: Int)
    case viewport(Double)
    case columns(Int)

    var description: String {
        switch self {
        case let .insert(id, insertion):
            guard let insertion else { return "insert(\(id))" }
            return "insert(\(id), column=\(insertion.column), slot=\(insertion.slot), "
                + "vertical=\(insertion.vertical), group=\(String(describing: insertion.group)))"
        case let .remove(id):
            return "remove(\(id))"
        case let .move(id, column, slot, dropArea):
            return "move(\(id), column=\(column), slot=\(slot), dropArea=\(dropArea))"
        case .prune:
            return "prune"
        case let .addGroup(firstColumn, count, group):
            return "addGroup(firstColumn=\(firstColumn), count=\(count), group=\(group))"
        case let .resizeGroup(id, horizontal, boundary, delta):
            return "resizeGroup(\(id), horizontal=\(horizontal), boundary=\(boundary), delta=\(delta))"
        case let .anchor(column, direction):
            return "anchor(column=\(column), direction=\(direction))"
        case let .viewport(value):
            return "viewport(\(value))"
        case let .columns(count):
            return "columns(\(count))"
        }
    }
}

enum ModelRun {
    static let area = Box(x: 0, y: 0, width: 1000, height: 800)

    static func ops(seed: UInt64, count: Int) -> [ModelOp] {
        var rng = SplitMix64(seed: seed)
        var nextID: WindowId = 1
        var issued: [WindowId] = []
        var nextGroup: GroupId = 1
        var result: [ModelOp] = []
        for _ in 0..<count {
            switch rng.int(100) {
            case 0..<30:
                let id: WindowId
                if !issued.isEmpty && rng.chance(1, of: 8) {
                    id = rng.pick(issued)
                } else {
                    id = nextID
                    nextID += 1
                    issued.append(id)
                }
                if rng.chance(2, of: 3) {
                    let insertion = Insertion(
                        column: rng.int(5),
                        slot: rng.int(4),
                        vertical: rng.chance(1, of: 2),
                        group: rng.chance(1, of: 2) && nextGroup > 1
                            ? GroupId(rng.int(Int(nextGroup))) + 1 : nil,
                        referenceColumn: rng.chance(1, of: 2) ? rng.int(5) : nil,
                        referenceSlot: rng.chance(1, of: 2) ? rng.int(4) : nil
                    )
                    result.append(.insert(id, insertion))
                } else {
                    result.append(.insert(id, nil))
                }
            case 30..<45:
                let id = issued.isEmpty ? 99 : rng.pick(issued)
                result.append(.remove(id))
            case 45..<65:
                let id = issued.isEmpty ? 98 : rng.pick(issued)
                result.append(
                    .move(id, column: rng.int(5), slot: rng.int(4), dropArea: rng.chance(1, of: 2)))
            case 65..<70:
                result.append(.prune)
            case 70..<80:
                let group = nextGroup
                nextGroup += 1
                result.append(
                    .addGroup(firstColumn: rng.int(5), count: rng.int(4) + 1, group: group))
            case 80..<87:
                result.append(
                    .resizeGroup(
                        GroupId(rng.int(Int(nextGroup))) + 1,
                        horizontal: rng.chance(1, of: 2),
                        boundary: rng.int(3),
                        delta: Double(rng.int(120) - 60)))
            case 87..<92:
                result.append(.anchor(column: rng.int(5), direction: rng.chance(1, of: 2) ? 1 : -1))
            case 92..<96:
                result.append(.viewport(Double(rng.int(1400))))
            default:
                result.append(.columns(rng.int(4) + 1))
            }
        }
        return result
    }

    static func replay(_ ops: [ModelOp]) -> (reason: String?, step: Int) {
        var state = WorkspaceState()
        var expected = Set<WindowId>()
        var policy = LayoutPolicy(visibleColumns: 2)
        for (index, op) in ops.enumerated() {
            let before = state
            let applied = apply(op, &state, &policy)
            if !applied, state != before {
                return ("invariant=planMoveContract", index)
            }
            switch op {
            case let .insert(id, _):
                if !expected.insert(id).inserted && state != before {
                    return ("invariant=duplicateInsertChangedLayout", index)
                }
            case let .move(id, _, _, _) where applied: expected.insert(id)
            case let .remove(id): expected.remove(id)
            default: break
            }
            let actual = Set(state.columns.joined())
            if actual != expected {
                let missing = expected.subtracting(actual).sorted()
                let unexpected = actual.subtracting(expected).sorted()
                return ("invariant=windowMembership missing=\(missing) unexpected=\(unexpected)", index)
            }
            let report = state.audit(policy)
            if let first = report.first {
                return ("invariant=\(first.description)", index)
            }
            let geometry = Model.geometry(
                state, area, 1 / Double(policy.visibleColumns), columnGap: 4, rowGap: 4)
            if geometry.boxes.count != expected.count || !geometry.contentWidth.isFinite {
                return ("invariant=geometryCoverage", index)
            }
            for id in expected {
                guard let box = geometry.boxes[id], box.x.isFinite, box.y.isFinite,
                      box.width.isFinite, box.width > 0, box.height.isFinite, box.height > 0 else {
                    return ("invariant=invalidBox window=\(id)", index)
                }
            }
            if state.columns.contains(where: \.isEmpty) {
                let column = state.columns.firstIndex(where: \.isEmpty) ?? 0
                if Model.pageForColumn(state, policy: policy, column: column, direction: 1) != nil {
                    return ("invariant=pageForColumn did not refuse an empty column", index)
                }
            }
        }
        return (nil, -1)
    }

    @discardableResult
    static func apply(_ op: ModelOp, _ state: inout WorkspaceState, _ policy: inout LayoutPolicy) -> Bool {
        var applied = true
        switch op {
        case let .insert(id, insertion):
            Model.insert(&state, id, insertion, policy: policy)
        case let .remove(id):
            Model.remove(&state, id, policy: policy)
        case let .move(id, column, slot, dropArea):
            let geometry = Model.geometry(
                state, area, 1.0 / Double(max(policy.visibleColumns, 1)), columnGap: 4)
            let point = movePoint(
                state, geometry.boxes, column: column, slot: slot, dropArea: dropArea)
            let planned = Model.planMove(
                state, id, geometry.boxes, point,
                dropArea: dropArea ? area : nil, policy: policy)
            if let planned { state = planned } else { applied = false }
        case .prune:
            Model.pruneGroups(&state, policy: policy)
        case let .addGroup(firstColumn, count, group):
            let slots = min(count, max(policy.visibleColumns, 1))
            guard firstColumn >= 0, firstColumn < state.columns.count else { return true }
            let end = min(firstColumn + slots, state.columns.count)
            let covered = end - firstColumn
            guard covered > 0,
                (firstColumn..<end).allSatisfy({ !state.columns[$0].isEmpty }),
                !state.pageGroups.contains(where: {
                    $0.firstColumn == firstColumn && $0.columnShares.count == covered
                })
            else { return true }
            let shares = [Double](repeating: 1.0 / Double(covered), count: covered)
            var rows: [[Double]] = []
            for column in firstColumn..<end {
                let members = state.columns[column].count
                rows.append([Double](repeating: 1.0 / Double(members), count: members))
            }
            state.pageGroups.append(
                PageGroup(
                    id: group, firstColumn: firstColumn, columnShares: shares,
                    rowShares: rows))
            state.nextGroupId = max(state.nextGroupId, group + 1)
            Model.pruneGroups(&state, policy: policy)
        case let .resizeGroup(id, horizontal, boundary, delta):
            Model.resizeGroupBoundary(
                &state, group: id, horizontal: horizontal, localColumn: 0,
                boundary: boundary, deltaPixels: delta, area: area, gap: 4, snap: false)
        case let .anchor(column, direction):
            guard !state.columns.isEmpty else { return true }
            let clamped = min(column, state.columns.count - 1)
            state.displayedPage = Model.pageForColumn(
                state, policy: policy, column: clamped, direction: direction)
            Model.normalizeDisplayedPage(&state, policy: policy)
        case let .viewport(value):
            let columnWidth = area.width / Double(max(policy.visibleColumns, 1))
            let contentWidth = Double(state.columns.count) * columnWidth
            state.viewport = Model.clampViewport(value, contentWidth, area.width)
        case let .columns(count):
            let next = LayoutPolicy(visibleColumns: min(max(count, 1), 4))
            policy = next
            Model.pruneGroups(&state, policy: policy)
        }
        return applied
    }

    private static func movePoint(
        _ state: WorkspaceState,
        _ boxes: [WindowId: Box],
        column: Int,
        slot: Int,
        dropArea: Bool
    ) -> Point {
        if state.columns.indices.contains(column), state.columns[column].indices.contains(slot),
            let id = state.columns[column].indices.contains(slot) ? state.columns[column][slot] : nil,
            let box = boxes[id], dropArea
        {
            switch (column + slot) % 4 {
            case 0: return Point(x: box.x + 1, y: box.y + 1)
            case 1: return Point(x: box.x + box.width - 1, y: box.y + 1)
            case 2: return Point(x: box.x + 1, y: box.y + box.height - 1)
            default: return Point(x: box.x + box.width / 2, y: box.y + box.height / 2)
            }
        }
        if state.columns.indices.contains(column), !state.columns[column].isEmpty,
            let box = boxes[state.columns[column][0]], dropArea
        {
            return Point(x: box.x + 2, y: box.y + 2)
        }
        return Point(x: -20, y: -20)
    }
}

struct PropertyFailure {
    let label: String
    let seed: UInt64
    let step: Int
    let op: String
    let reason: String
    let minimal: [String]
    let exhausted: Bool

    var text: String {
        var lines = [
            "property \(label): seed=\(seed) step=\(step) op=\(op) \(reason)",
            "minimal: \(minimal.joined(separator: " ")) (\(minimal.count) ops"
                + (exhausted ? ", shrunk-to-budget" : "") + ")",
            "replay: WM_PROPERTY_CASES=1 WM_PROPERTY_SEED=\(seed) swift run wm-diagnostics --self-test",
        ]
        if minimal.isEmpty { lines[1] = "minimal: empty" }
        return lines.joined(separator: "\n")
    }
}

enum PropertyDriver {
    static let seeds: [UInt64] = (1...20).map { 0x9E37_79B9_7F4A_7C15 &* UInt64($0) }

    static func shrink<Op>(
        _ ops: [Op],
        budget: Int,
        reproduces: ([Op]) -> String?
    ) -> (ops: [Op], reason: String?, exhausted: Bool) {
        var current = ops
        var reason = reproduces(current)
        var replays = 1
        var changed = true
        while changed {
            changed = false
            for index in stride(from: current.count - 1, through: 0, by: -1) {
                guard replays < budget else {
                    return (current, reason, true)
                }
                var candidate = current
                candidate.remove(at: index)
                replays += 1
                if let candidateReason = reproduces(candidate) {
                    current = candidate
                    reason = candidateReason
                    changed = true
                }
            }
        }
        return (current, reason, false)
    }

    static func run<Op>(
        _ label: String,
        count: Int,
        seeds seedList: [UInt64]? = nil,
        generate: (UInt64, Int) -> [Op],
        describe: (Op) -> String,
        replay: (UInt64, [Op]) -> (reason: String?, step: Int)
    ) -> [String] {
        let env = ProcessInfo.processInfo.environment
        let defaults = seedList ?? Self.seeds
        let custom = env["WM_PROPERTY_CASES"] != nil || env["WM_PROPERTY_SEED"] != nil
        guard let start = UInt64(env["WM_PROPERTY_SEED"] ?? "0"),
              let cases = Int(env["WM_PROPERTY_CASES"] ?? "1"), cases > 0 else {
            return ["WM_PROPERTY_SEED must be UInt64 and WM_PROPERTY_CASES must be a positive integer"]
        }
        let total = custom ? cases : defaults.count
        for index in 0..<total {
            let seed = custom ? start &+ UInt64(index) : defaults[index]
            if custom {
                FileHandle.standardError.write(Data("property \(label): seed=\(seed) (\(index + 1)/\(total))\n".utf8))
            }
            let ops = generate(seed, count)
            let outcome = replay(seed, ops)
            guard let original = outcome.reason else { continue }
            let shrunk = shrink(ops, budget: 4 * ops.count) { candidate in
                guard let reason = replay(seed, candidate).reason,
                      reason.split(separator: " ").first == original.split(separator: " ").first else { return nil }
                return reason
            }
            let step = replay(seed, shrunk.ops).step
            let failure = PropertyFailure(
                label: label, seed: seed, step: step,
                op: shrunk.ops.indices.contains(step) ? describe(shrunk.ops[step]) : "<initial>",
                reason: shrunk.reason ?? original,
                minimal: shrunk.ops.map(describe),
                exhausted: shrunk.exhausted)
            return [failure.text]
        }
        if custom { print("property \(label): passed \(total) sequences of \(count) operations starting at \(start)") }
        return []
    }
}

extension SelfTest {
    mutating func modelProperty() {
        let failures = PropertyDriver.run(
            "model",
            count: 150,
            generate: ModelRun.ops,
            describe: \.description,
            replay: { _, ops in ModelRun.replay(ops) }
        )
        for failure in failures {
            check(false, "\n" + failure)
        }
        if failures.isEmpty {
            check(true, "the model property suite found no invariant violation")
        }
        modelShrinker()
    }

    mutating func modelShrinker() {
        let ops = [0, 1, 2, 3, 4]
        let shrunk = PropertyDriver.shrink(ops, budget: 20) { candidate in
            candidate.contains(4) ? "invariant=synthetic" : nil
        }
        check(shrunk.ops == [4], "the shrinker keeps only the op that reproduces")
        check(!shrunk.exhausted, "the shrinker finishes inside its replay budget")
        let limited = PropertyDriver.shrink(ops, budget: 2) { candidate in
            candidate.contains(4) ? "invariant=synthetic" : nil
        }
        check(limited.exhausted, "the shrinker reports an exhausted budget")
        check(limited.ops.count > 1, "an exhausted shrinker keeps the ops it could not drop")
    }
}
