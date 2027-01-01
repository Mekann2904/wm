import Foundation

public typealias WindowId = UInt64
public typealias GroupId = UInt64

public struct Insertion: Equatable {
    public var column: Int = 0
    public var slot: Int = 0
    public var vertical: Bool = false
    public var group: GroupId?
    public var referenceColumn: Int?
    public var referenceSlot: Int?

    public init(
        column: Int = 0,
        slot: Int = 0,
        vertical: Bool = false,
        group: GroupId? = nil,
        referenceColumn: Int? = nil,
        referenceSlot: Int? = nil
    ) {
        self.column = column
        self.slot = slot
        self.vertical = vertical
        self.group = group
        self.referenceColumn = referenceColumn
        self.referenceSlot = referenceSlot
    }
}

public struct SlotAddress: Equatable {
    public var column: Int
    public var slot: Int
    public var alone: Bool

    public init(column: Int, slot: Int, alone: Bool) {
        self.column = column
        self.slot = slot
        self.alone = alone
    }
}

public struct Geometry {
    public var boxes: [WindowId: Box] = [:]
    public var contentWidth: Double = 0

    public init(boxes: [WindowId: Box] = [:], contentWidth: Double = 0) {
        self.boxes = boxes
        self.contentWidth = contentWidth
    }
}

public struct LayoutPolicy: Equatable {
    public var visibleColumns: Int
    public init(visibleColumns: Int = 2) { self.visibleColumns = visibleColumns }
}

public struct DisplayedPage: Equatable, Codable {
    public var anchorWindow: WindowId
    public var columnCount: Int
    public init(anchorWindow: WindowId, columnCount: Int) {
        self.anchorWindow = anchorWindow
        self.columnCount = columnCount
    }
}

public struct PageGroup: Equatable, Codable {
    public var id: GroupId
    public var firstColumn: Int
    public var columnShares: [Double]
    public var rowShares: [[Double]]

    public init(
        id: GroupId,
        firstColumn: Int,
        columnShares: [Double],
        rowShares: [[Double]]
    ) {
        self.id = id
        self.firstColumn = firstColumn
        self.columnShares = columnShares
        self.rowShares = rowShares
    }
}

public struct WorkspaceState: Equatable, Codable {
    public var columns: [[WindowId]] = []
    public var viewport: Double = 0
    public var focused: WindowId?
    public var displayedPage: DisplayedPage?
    public var pageGroups: [PageGroup] = []
    public var nextGroupId: GroupId = 1

    public init(
        columns: [[WindowId]] = [],
        viewport: Double = 0,
        focused: WindowId? = nil,
        displayedPage: DisplayedPage? = nil,
        pageGroups: [PageGroup] = [],
        nextGroupId: GroupId = 1
    ) {
        self.columns = columns
        self.viewport = viewport
        self.focused = focused
        self.displayedPage = displayedPage
        self.pageGroups = pageGroups
        self.nextGroupId = nextGroupId
    }
}

public enum Model {
    /// The greatest id a page group holds, because `nextGroupId` must stay ahead of every group.
    static let lastGroupID: GroupId = GroupId.max - 1

    public static func groupAtColumn(_ state: WorkspaceState, _ column: Int) -> GroupId? {
        state.pageGroups.first {
            column >= $0.firstColumn && column < $0.firstColumn + $0.columnShares.count
        }?.id
    }

    private static func normalizeShares(_ shares: inout [Double]) {
        guard !shares.isEmpty else { return }
        let sum = shares.reduce(0, +)
        guard sum.isFinite, sum > 1e-9, shares.allSatisfy({ $0 > 0 && $0 / sum > 0 }) else {
            shares = Array(repeating: 1.0 / Double(shares.count), count: shares.count)
            return
        }
        for index in shares.indices {
            shares[index] /= sum
        }
    }

    private static func eraseShare(_ shares: inout [Double], at index: Int) {
        guard shares.indices.contains(index) else { return }
        let removed = shares.remove(at: index)
        guard !shares.isEmpty else { return }
        shares[min(index, shares.count - 1)] += removed
        normalizeShares(&shares)
    }

    private static func splitShare(_ shares: inout [Double], at insertion: Int, reference: Int?) {
        if shares.isEmpty {
            shares = [1]
            return
        }
        let donor = reference.flatMap { shares.indices.contains($0) ? $0 : nil }
            ?? min(insertion, shares.count - 1)
        let added = shares[donor] / 2
        shares[donor] -= added
        shares.insert(added, at: min(insertion, shares.count))
        normalizeShares(&shares)
    }

    private static func groupContains(_ group: PageGroup, column: Int) -> Bool {
        column >= group.firstColumn && column < group.firstColumn + group.columnShares.count
    }

    private static func groupMemberCount(_ state: WorkspaceState, _ group: PageGroup) -> Int {
        guard groupRangeFits(group, state.columns.count) else { return 0 }
        let end = group.firstColumn + group.columnShares.count
        guard group.firstColumn < end else { return 0 }
        return state.columns[group.firstColumn..<end].reduce(0) { $0 + $1.count }
    }

    private static func repairGroupShape(_ state: WorkspaceState, _ group: inout PageGroup) {
        normalizeShares(&group.columnShares)
        if group.rowShares.count != group.columnShares.count {
            group.rowShares = Array(repeating: [], count: group.columnShares.count)
        }
        for local in group.rowShares.indices {
            let column = group.firstColumn + local
            guard state.columns.indices.contains(column) else { break }
            if group.rowShares[local].count != state.columns[column].count {
                group.rowShares[local] = Array(repeating: 1, count: state.columns[column].count)
            }
            normalizeShares(&group.rowShares[local])
        }
    }

    public static func displayedPageValid(
        _ state: WorkspaceState,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> Bool {
        guard let page = state.displayedPage else { return true }
        guard let column = state.columns.firstIndex(where: { $0.contains(page.anchorWindow) }) else {
            return false
        }
        return page.columnCount > 0 && page.columnCount <= policy.visibleColumns
            && column + page.columnCount <= state.columns.count
    }

    public static func normalizeDisplayedPage(
        _ state: inout WorkspaceState,
        policy: LayoutPolicy = LayoutPolicy()
    ) {
        if !displayedPageValid(state, policy: policy) { state.displayedPage = nil }
    }

    public static func pruneGroups(_ state: inout WorkspaceState, policy: LayoutPolicy = LayoutPolicy()) {
        if state.pageGroups.isEmpty {
            normalizeDisplayedPage(&state, policy: policy)
            return
        }
        let snapshot = state
        state.pageGroups = state.pageGroups.filter { group in
            !(group.id > lastGroupID
                || policy.visibleColumns <= 0 || group.columnShares.isEmpty
                || group.columnShares.count > policy.visibleColumns
                || !groupRangeFits(group, snapshot.columns.count)
                || groupMemberCount(snapshot, group) < 2)
        }
        for index in state.pageGroups.indices {
            var group = state.pageGroups[index]
            repairGroupShape(state, &group)
            state.pageGroups[index] = group
            state.nextGroupId = max(state.nextGroupId, group.id + 1)
        }
        state.pageGroups.sort {
            $0.firstColumn == $1.firstColumn ? $0.id < $1.id : $0.firstColumn < $1.firstColumn
        }
        normalizeDisplayedPage(&state, policy: policy)
    }

    public static func planInsertion(
        _ state: WorkspaceState,
        _ targets: [WindowId: Box],
        _ point: Point,
        dropArea: Box? = nil
    ) -> Insertion? {
        func insertionFor(
            _ columnIndex: Int,
            _ windowIndex: Int,
            _ box: Box,
            _ candidate: Point
        ) -> Insertion {
            let group = groupAtColumn(state, columnIndex)
            let nx = box.width > 0 ? (candidate.x - box.x) / box.width : 0.5
            let ny = box.height > 0 ? (candidate.y - box.y) / box.height : 0.5
            let distH = min(nx, 1.0 - nx)
            let distV = min(ny, 1.0 - ny)
            if distH <= distV {
                return Insertion(
                    column: nx < 0.5 ? columnIndex : columnIndex + 1,
                    slot: 0,
                    vertical: false,
                    group: group,
                    referenceColumn: columnIndex,
                    referenceSlot: windowIndex
                )
            }
            return Insertion(
                column: columnIndex,
                slot: ny < 0.5 ? windowIndex : windowIndex + 1,
                vertical: true,
                group: group,
                referenceColumn: columnIndex,
                referenceSlot: windowIndex
            )
        }

        struct Candidate {
            let column: Int
            let slot: Int
            let box: Box
            let distanceSquared: Double
        }
        var nearest: Candidate?
        for (columnIndex, column) in state.columns.enumerated() {
            for (windowIndex, id) in column.enumerated() {
                guard let box = targets[id] else { continue }
                if box.contains(point) {
                    return insertionFor(columnIndex, windowIndex, box, point)
                }
                let dx = max(max(box.x - point.x, 0), point.x - (box.x + box.width))
                let dy = max(max(box.y - point.y, 0), point.y - (box.y + box.height))
                let distanceSquared = dx * dx + dy * dy
                if nearest == nil || distanceSquared < nearest!.distanceSquared {
                    nearest = Candidate(
                        column: columnIndex,
                        slot: windowIndex,
                        box: box,
                        distanceSquared: distanceSquared
                    )
                }
            }
        }

        guard let dropArea, let nearest, dropArea.contains(point) else { return nil }
        let snapped = Point(
            x: min(max(point.x, nearest.box.x), nearest.box.x + nearest.box.width),
            y: min(max(point.y, nearest.box.y), nearest.box.y + nearest.box.height)
        )
        return insertionFor(nearest.column, nearest.slot, nearest.box, snapped)
    }

    public static func insert(
        _ state: inout WorkspaceState,
        _ id: WindowId,
        _ requestedInsertion: Insertion? = nil,
        policy: LayoutPolicy = LayoutPolicy()
    ) {
        guard !state.columns.contains(where: { $0.contains(id) }) else { return }
        guard var insertion = requestedInsertion,
            insertion.column >= 0, insertion.slot >= 0,
            insertion.column <= state.columns.count
        else {
            state.columns.append([id])
            pruneGroups(&state, policy: policy)
            return
        }

        if !insertion.vertical {
            var insertedColumn = insertion.column
            for group in state.pageGroups {
                let start = group.firstColumn
                let end = start + group.columnShares.count
                let requested = insertion.group == group.id
                if requested, insertedColumn >= start, insertedColumn <= end,
                    group.columnShares.count >= policy.visibleColumns
                {
                    insertedColumn = insertedColumn <= start ? start : end
                    insertion.group = nil
                    break
                }
            }
            insertion.column = insertedColumn

            var groupIndex = 0
            while groupIndex < state.pageGroups.count {
                var group = state.pageGroups[groupIndex]
                let start = group.firstColumn
                let end = start + group.columnShares.count
                let requested = insertion.group == group.id
                let inside = insertedColumn > start && insertedColumn < end
                let joins = requested && insertedColumn >= start && insertedColumn <= end
                    && group.columnShares.count < policy.visibleColumns

                if inside && !joins {
                    state.pageGroups.remove(at: groupIndex)
                    continue
                }
                if insertedColumn < start || (insertedColumn == start && !joins) {
                    group.firstColumn += 1
                    state.pageGroups[groupIndex] = group
                    groupIndex += 1
                    continue
                }
                if joins {
                    let local = insertedColumn - start
                    let reference = insertion.referenceColumn.flatMap {
                        ($0 >= start && $0 < end) ? $0 - start : nil
                    }
                    splitShare(&group.columnShares, at: local, reference: reference)
                    group.rowShares.insert([1], at: min(local, group.rowShares.count))
                    state.pageGroups[groupIndex] = group
                }
                groupIndex += 1
            }

            state.columns.insert([id], at: insertedColumn)
            pruneGroups(&state, policy: policy)
            return
        }

        guard state.columns.indices.contains(insertion.column) else {
            state.columns.append([id])
            pruneGroups(&state, policy: policy)
            return
        }
        let columnIndex = insertion.column
        let slot = min(insertion.slot, state.columns[columnIndex].count)
        for index in state.pageGroups.indices where groupContains(state.pageGroups[index], column: columnIndex) {
            var group = state.pageGroups[index]
            let local = columnIndex - group.firstColumn
            if !group.rowShares.indices.contains(local) { repairGroupShape(state, &group) }
            let reference = insertion.referenceSlot.flatMap {
                group.rowShares[local].indices.contains($0) ? $0 : nil
            }
            splitShare(&group.rowShares[local], at: slot, reference: reference)
            state.pageGroups[index] = group
        }
        state.columns[columnIndex].insert(id, at: slot)
        pruneGroups(&state, policy: policy)
    }

    public static func remove(
        _ state: inout WorkspaceState,
        _ id: WindowId,
        policy: LayoutPolicy = LayoutPolicy(),
        preserveDegenerate: Bool = false
    ) {
        while let column = state.columns.firstIndex(where: { $0.contains(id) }),
            let slot = state.columns[column].firstIndex(of: id)
        {
            removeSlot(&state, column, slot, policy: policy, preserveDegenerate: preserveDegenerate)
        }
    }

    private static func removeSlot(
        _ state: inout WorkspaceState,
        _ columnIndex: Int,
        _ slotIndex: Int,
        policy: LayoutPolicy,
        preserveDegenerate: Bool
    ) {
        let id = state.columns[columnIndex][slotIndex]
        let removesColumn = state.columns[columnIndex].count == 1
        var groupIndex = 0
        while groupIndex < state.pageGroups.count {
            var group = state.pageGroups[groupIndex]
            if groupContains(group, column: columnIndex) {
                if removesColumn {
                    state.pageGroups.remove(at: groupIndex)
                    continue
                }
                let local = columnIndex - group.firstColumn
                if !group.rowShares.indices.contains(local) { repairGroupShape(state, &group) }
                eraseShare(&group.rowShares[local], at: slotIndex)
                state.pageGroups[groupIndex] = group
            } else if removesColumn && columnIndex < group.firstColumn {
                group.firstColumn -= 1
                state.pageGroups[groupIndex] = group
            }
            groupIndex += 1
        }

        state.columns[columnIndex].remove(at: slotIndex)
        if state.columns[columnIndex].isEmpty { state.columns.remove(at: columnIndex) }

        if state.displayedPage?.anchorWindow == id, !state.columns.contains(where: { $0.contains(id) }) {
            if state.columns.isEmpty {
                state.displayedPage = nil
            } else if let count = state.displayedPage.map({ min($0.columnCount, state.columns.count) }), count > 0 {
                let first = min(columnIndex, state.columns.count - count)
                let column = state.columns[first]
                if column.isEmpty {
                    state.displayedPage = nil
                } else {
                    state.displayedPage = DisplayedPage(
                        anchorWindow: column[min(slotIndex, column.count - 1)],
                        columnCount: count
                    )
                }
            } else {
                state.displayedPage = nil
            }
        }

        if preserveDegenerate {
            state.pageGroups.removeAll {
                $0.columnShares.isEmpty || policy.visibleColumns <= 0
                    || $0.columnShares.count > policy.visibleColumns
            }
            for index in state.pageGroups.indices {
                var group = state.pageGroups[index]
                repairGroupShape(state, &group)
                state.pageGroups[index] = group
            }
            normalizeDisplayedPage(&state, policy: policy)
        } else {
            pruneGroups(&state, policy: policy)
        }
    }

    public static func planRemoval(
        _ state: WorkspaceState,
        _ id: WindowId,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> WorkspaceState {
        var planned = state
        remove(&planned, id, policy: policy)
        return planned
    }

    public static func planMove(
        _ state: WorkspaceState,
        _ id: WindowId,
        _ targets: [WindowId: Box],
        _ point: Point,
        dropArea: Box? = nil,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> WorkspaceState? {
        if let dropArea, !dropArea.contains(point) {
            return nil
        }
        var planned = state
        remove(&planned, id, policy: policy, preserveDegenerate: true)
        let insertion = planInsertion(planned, targets, point, dropArea: dropArea)
        if dropArea != nil, insertion == nil, !planned.columns.isEmpty {
            return nil
        }
        insert(&planned, id, insertion, policy: policy)
        return planned
    }

    public static func planRestore(
        _ state: WorkspaceState,
        _ id: WindowId,
        _ origin: SlotAddress,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> WorkspaceState {
        var planned = state
        while planned.columns.contains(where: { $0.contains(id) }) {
            remove(&planned, id, policy: policy)
        }
        if origin.alone {
            let column = min(max(origin.column, 0), planned.columns.count)
            insert(&planned, id, Insertion(column: column), policy: policy)
        } else if planned.columns.isEmpty {
            insert(&planned, id, nil, policy: policy)
        } else {
            let column = min(max(origin.column, 0), planned.columns.count - 1)
            insert(
                &planned,
                id,
                Insertion(column: column, slot: max(origin.slot, 0), vertical: true),
                policy: policy
            )
        }
        return planned
    }

    public static func reconcile(
        _ state: inout WorkspaceState,
        _ ids: [WindowId],
        _ planner: ((WorkspaceState, WindowId) -> Insertion?)? = nil,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> [WindowId] {
        let present = Set(ids)
        var stale: [WindowId] = []
        var known = Set<WindowId>()
        known.reserveCapacity(present.count)
        var duplicates: [(Int, Int)] = []
        for (column, windows) in state.columns.enumerated() {
            for (slot, id) in windows.enumerated() {
                if !present.contains(id) {
                    stale.append(id)
                } else if !known.insert(id).inserted {
                    duplicates.append((column, slot))
                }
            }
        }
        for (column, slot) in duplicates.reversed() {
            removeSlot(&state, column, slot, policy: policy, preserveDegenerate: false)
        }
        if stale.isEmpty && known.count == present.count {
            return []
        }
        for id in stale { remove(&state, id, policy: policy) }

        var added: [WindowId] = []
        for id in ids {
            if known.contains(id) { continue }
            Model.insert(&state, id, planner?(state, id) ?? nil, policy: policy)
            known.insert(id)
            added.append(id)
        }
        return added
    }

    public static func reconstruct(_ boxes: [WindowId: Box], _ workAreaX: Double) -> WorkspaceState {
        let items = boxes.sorted { left, right in
            if left.value.x != right.value.x { return left.value.x < right.value.x }
            if left.value.y != right.value.y { return left.value.y < right.value.y }
            return left.key < right.key
        }

        var state = WorkspaceState()
        var columnX: Double = 0
        var columnWidth: Double = 0
        for (id, box) in items {
            let sameColumn = !state.columns.isEmpty
                && abs(box.x - columnX) <= max(1.0, min(box.width, columnWidth) * 0.25)
            if !sameColumn {
                state.columns.append([])
                columnX = box.x
                columnWidth = box.width
            }
            state.columns[state.columns.count - 1].append(id)
        }
        for index in state.columns.indices {
            state.columns[index].sort { lhs, rhs in
                if boxes[lhs]!.y != boxes[rhs]!.y { return boxes[lhs]!.y < boxes[rhs]!.y }
                return lhs < rhs
            }
        }

        if let first = items.first {
            state.viewport = max(0.0, workAreaX - first.value.x)
        }
        return state
    }

    public static func geometry(
        _ state: WorkspaceState,
        _ area: Box,
        _ columnWidth: Double,
        columnGap: Double = 0,
        rowGap: Double = 0
    ) -> Geometry {
        var result = Geometry()
        if state.columns.isEmpty { return result }

        var totalWindows = 0
        for column in state.columns { totalWindows += column.count }
        result.boxes.reserveCapacity(totalWindows)

        let width = max(
            area.width * columnWidth,
            area.width / Double(state.columns.count)
        )
        var x = area.x
        for column in state.columns {
            let rowCount = Double(column.count)
            let height = rowCount <= 1
                ? area.height
                : (area.height - rowGap * (rowCount - 1)) / rowCount
            var y = area.y
            for id in column {
                result.boxes[id] = Box(x: x, y: y, width: width, height: height)
                y += height + rowGap
            }
            x += width + columnGap
        }
        result.contentWidth = x - area.x - columnGap
        return result
    }

    public static func geometry(
        _ state: WorkspaceState,
        _ area: Box,
        columnWidths: [Double],
        rowHeights: [[Double]] = [],
        columnGap: Double = 0,
        rowGap: Double = 0
    ) -> Geometry {
        guard columnWidths.count == state.columns.count else {
            return geometry(
                state,
                area,
                columnWidths.first ?? 1,
                columnGap: columnGap,
                rowGap: rowGap
            )
        }
        var result = Geometry()
        guard !state.columns.isEmpty else { return result }
        var totalWindows = 0
        for column in state.columns { totalWindows += column.count }
        result.boxes.reserveCapacity(totalWindows)
        let hasRows = rowHeights.count == state.columns.count
        var x = area.x
        for columnIndex in state.columns.indices {
            if columnIndex > 0 { x += columnGap }
            let width = area.width * columnWidths[columnIndex]
            let column = state.columns[columnIndex]
            let count = Double(column.count)
            let customRows = hasRows && rowHeights[columnIndex].count == column.count
            let equalHeight = count <= 1 ? area.height
                : (area.height - rowGap * (count - 1)) / count
            var y = area.y
            for slot in column.indices {
                if slot > 0 { y += rowGap }
                let height = customRows ? area.height * rowHeights[columnIndex][slot] : equalHeight
                result.boxes[column[slot]] = Box(x: x, y: y, width: width, height: height)
                y += height
            }
            x += width
        }
        result.contentWidth = x - area.x
        return result
    }

    public static func groupVisiblePage(
        _ state: inout WorkspaceState,
        policy: LayoutPolicy,
        geometry: Geometry,
        viewport: Double,
        areaWidth: Double
    ) -> GroupId? {
        let epsilon = 1e-6
        var visible: [Int] = []
        for column in state.columns.indices {
            guard let id = state.columns[column].first, let box = geometry.boxes[id] else { continue }
            if box.x >= viewport - epsilon,
                box.x + box.width <= viewport + areaWidth + epsilon
            {
                visible.append(column)
            }
        }
        guard !visible.isEmpty else { return nil }

        var bestStart = 0
        var bestLength = 1
        var runStart = 0
        for index in 1...visible.count {
            if index < visible.count, visible[index] == visible[index - 1] + 1 { continue }
            let length = index - runStart
            if length > bestLength {
                bestStart = runStart
                bestLength = length
            }
            runStart = index
        }
        let first = visible[bestStart]
        let count = bestLength
        guard policy.visibleColumns > 0, count <= policy.visibleColumns else { return nil }
        let members = state.columns[first..<(first + count)].reduce(0) { $0 + $1.count }
        guard members >= 2 else { return nil }
        if let existing = state.pageGroups.first(where: {
            $0.firstColumn == first && $0.columnShares.count == count
        }) { return existing.id }
        guard (1...lastGroupID).contains(state.nextGroupId) else { return nil }

        var columns: [Double] = []
        var rows: [[Double]] = []
        for column in first..<(first + count) {
            let windows = state.columns[column]
            columns.append(windows.first.flatMap { geometry.boxes[$0]?.width } ?? 1)
            var heights = windows.map { geometry.boxes[$0]?.height ?? 1 }
            normalizeShares(&heights)
            rows.append(heights)
        }
        normalizeShares(&columns)
        let id = state.nextGroupId
        state.nextGroupId += 1
        state.pageGroups.append(PageGroup(
            id: id,
            firstColumn: first,
            columnShares: columns,
            rowShares: rows
        ))
        pruneGroups(&state, policy: policy)
        return state.pageGroups.contains(where: { $0.id == id }) ? id : nil
    }

    public static func groupsValid(
        _ state: WorkspaceState,
        policy: LayoutPolicy = LayoutPolicy()
    ) -> Bool {
        guard policy.visibleColumns > 0 else { return false }
        var ids = Set<GroupId>()
        var ranges = Set<String>()
        for group in state.pageGroups {
            guard group.id != 0, ids.insert(group.id).inserted,
                !group.columnShares.isEmpty,
                group.columnShares.count <= policy.visibleColumns,
                groupRangeFits(group, state.columns.count),
                sharesValid(group.columnShares),
                group.rowShares.count == group.columnShares.count,
                groupMemberCount(state, group) >= 2,
                ranges.insert("\(group.firstColumn):\(group.columnShares.count)").inserted
            else { return false }
            for local in group.rowShares.indices {
                if group.rowShares[local].count != state.columns[group.firstColumn + local].count
                    || !sharesValid(group.rowShares[local]) { return false }
            }
        }
        return true
    }

    private static func sharesValid(_ shares: [Double]) -> Bool {
        !shares.isEmpty && shares.allSatisfy { $0 > 0 && $0.isFinite }
            && abs(shares.reduce(0, +) - 1) < 0.0001
    }

    public static func applyGroupColumnWidths(
        _ state: WorkspaceState,
        policy: LayoutPolicy,
        widths: [Double],
        gapFraction: Double,
        preferredGroup: GroupId? = nil,
        ordinaryOnly: Bool = false
    ) -> [Double] {
        guard widths.count == state.columns.count, !ordinaryOnly else { return widths }
        var result = widths
        var profiles: [PageGroup] = []
        if let preferredGroup {
            guard let preferred = state.pageGroups.first(where: { $0.id == preferredGroup }) else {
                return result
            }
            profiles.append(preferred)
        }
        profiles.append(contentsOf: state.pageGroups.filter { $0.id != preferredGroup })
        var claimed = Array(repeating: false, count: widths.count)
        for profile in profiles {
            guard policy.visibleColumns > 0,
                profile.columnShares.count <= policy.visibleColumns,
                profile.firstColumn >= 0,
                profile.firstColumn + profile.columnShares.count <= widths.count
            else { continue }
            let range = profile.firstColumn..<(profile.firstColumn + profile.columnShares.count)
            if range.contains(where: { claimed[$0] }) { continue }
            let available = max(0, 1 - max(0, gapFraction) * Double(profile.columnShares.count - 1))
            for local in profile.columnShares.indices {
                let column = profile.firstColumn + local
                result[column] = profile.columnShares[local] * available
                claimed[column] = true
            }
        }
        return result
    }

    public static func groupRowHeights(
        _ state: WorkspaceState,
        policy: LayoutPolicy,
        gapFraction: Double
    ) -> [[Double]] {
        var result = state.columns.map { column -> [Double] in
            guard !column.isEmpty else { return [] }
            let available = max(0, 1 - max(0, gapFraction) * Double(column.count - 1))
            return Array(repeating: available / Double(column.count), count: column.count)
        }
        for group in state.pageGroups where group.columnShares.count <= policy.visibleColumns {
            for local in group.rowShares.indices {
                let column = group.firstColumn + local
                guard result.indices.contains(column),
                    group.rowShares[local].count == result[column].count
                else { continue }
                let available = max(0, 1 - max(0, gapFraction) * Double(result[column].count - 1))
                for slot in result[column].indices {
                    result[column][slot] = group.rowShares[local][slot] * available
                }
            }
        }
        return result
    }

    @discardableResult
    public static func resizeGroupBoundary(
        _ state: inout WorkspaceState,
        group id: GroupId,
        horizontal: Bool,
        localColumn: Int,
        boundary: Int,
        deltaPixels: Double,
        area: Box,
        gap: Double,
        snap: Bool
    ) -> Bool {
        guard let groupIndex = state.pageGroups.firstIndex(where: { $0.id == id }) else {
            return false
        }
        var group = state.pageGroups[groupIndex]
        var shares: [Double]
        if horizontal {
            shares = group.columnShares
        } else {
            guard group.rowShares.indices.contains(localColumn) else { return false }
            shares = group.rowShares[localColumn]
        }
        guard shares.indices.contains(boundary), shares.indices.contains(boundary + 1) else {
            return false
        }
        let combined = shares[boundary] + shares[boundary + 1]
        let clientExtent = horizontal
            ? area.width - gap * Double(group.columnShares.count - 1)
            : area.height - gap * Double(shares.count - 1)
        let pairPixels = clientExtent * combined
        guard pairPixels > 0 else { return false }
        let raw = min(max(shares[boundary] / combined + deltaPixels / pairPixels, 0.25), 0.75)
        let first = combined * (snap ? snapSplitShare(raw) : raw)
        let second = combined - first
        guard abs(shares[boundary] - first) >= 1e-9
            || abs(shares[boundary + 1] - second) >= 1e-9
        else { return false }
        shares[boundary] = first
        shares[boundary + 1] = second
        if horizontal { group.columnShares = shares }
        else { group.rowShares[localColumn] = shares }
        state.pageGroups[groupIndex] = group
        return true
    }

    public static func snapSplitShare(_ share: Double) -> Double {
        let candidates = [0.25, 1.0 / 3.0, 0.5, 2.0 / 3.0, 0.75]
        var best = share
        var distance = 0.03
        for candidate in candidates where abs(candidate - share) < distance {
            distance = abs(candidate - share)
            best = candidate
        }
        return best
    }

    public static func profileForPage(_ state: WorkspaceState, _ page: DisplayedPage) -> GroupId? {
        guard let column = state.columns.firstIndex(where: { $0.contains(page.anchorWindow) }) else {
            return nil
        }
        return state.pageGroups.first {
            $0.firstColumn == column && $0.columnShares.count == page.columnCount
        }?.id
    }

    @inlinable
    public static func clampViewport(_ viewport: Double, _ contentWidth: Double, _ areaWidth: Double) -> Double {
        max(0.0, min(viewport, max(0.0, contentWidth - areaWidth)))
    }

    public static func pageAtViewport(
        _ state: WorkspaceState,
        policy: LayoutPolicy,
        geometry: Geometry,
        viewport: Double,
        areaWidth: Double,
        direction: Int
    ) -> DisplayedPage? {
        let slots = policy.visibleColumns
        guard slots > 0, !state.columns.isEmpty else { return nil }
        let epsilon = 1e-6
        let minEdge = viewport + epsilon
        let maxEdge = viewport + areaWidth - epsilon
        var firstHit = -1
        var lastHit = -1
        var hitCount = 0
        var contiguous = true
        var fallback: [Int]?
        for column in state.columns.indices {
            guard let id = state.columns[column].first, let box = geometry.boxes[id] else { continue }
            if box.x + box.width > minEdge, box.x < maxEdge {
                if hitCount == 0 {
                    firstHit = column
                    lastHit = column
                } else if contiguous && column == lastHit + 1 {
                    lastHit = column
                } else {
                    if contiguous {
                        contiguous = false
                        var list = Array(firstHit...lastHit)
                        list.append(column)
                        fallback = list
                    } else {
                        fallback?.append(column)
                    }
                }
                hitCount += 1
            }
        }
        guard hitCount >= slots else { return nil }
        let first: Int
        if direction <= 0 {
            first = firstHit
        } else if contiguous {
            first = lastHit - slots + 1
        } else {
            first = fallback![hitCount - slots]
        }
        return DisplayedPage(anchorWindow: state.columns[first][0], columnCount: slots)
    }

    public static func pageForColumn(
        _ state: WorkspaceState,
        policy: LayoutPolicy,
        column: Int,
        direction: Int
    ) -> DisplayedPage? {
        guard state.columns.indices.contains(column), policy.visibleColumns > 0 else { return nil }
        let slots = min(state.columns.count, policy.visibleColumns)
        let first = pageFirstColumn(
            column,
            state.columns.count,
            visibleColumns: policy.visibleColumns,
            direction: direction
        )
        return DisplayedPage(anchorWindow: state.columns[first][0], columnCount: slots)
    }

    public static func pageFirstColumn(
        _ focusedColumn: Int,
        _ columnCount: Int,
        visibleColumns: Int,
        direction: Int
    ) -> Int {
        guard columnCount > 0, visibleColumns > 0 else { return 0 }
        let focused = min(max(focusedColumn, 0), columnCount - 1)
        let slots = min(columnCount, visibleColumns)
        let lastPossible = columnCount - slots
        if direction > 0 {
            return min(max(focused + 1 - slots, 0), lastPossible)
        }
        return min(focused, lastPossible)
    }

    @inlinable
    public static func alignBoxToPixels(_ box: Box) -> Box {
        let left = box.x.rounded()
        let top = box.y.rounded()
        let right = (box.x + box.width).rounded()
        let bottom = (box.y + box.height).rounded()
        return Box(
            x: left,
            y: top,
            width: max(1, right - left),
            height: max(1, bottom - top)
        )
    }

    @inlinable
    public static func intersectsViewport(_ box: Box, _ viewport: Double, _ areaWidth: Double) -> Bool {
        box.x + box.width > viewport && box.x < viewport + areaWidth
    }

    @inlinable
    public static func panViewport(
        _ viewport: Double,
        _ maxViewport: Double,
        _ areaWidth: Double,
        _ direction: Int,
        _ columnWidth: Double,
        columnGap: Double = 0
    ) -> Double? {
        let atEdge = (direction > 0 && viewport >= maxViewport)
            || (direction < 0 && viewport <= 0)
        if atEdge { return nil }

        return max(
            0.0,
            min(
                viewport + Double(direction) * (areaWidth * columnWidth + columnGap),
                maxViewport
            )
        )
    }
}
