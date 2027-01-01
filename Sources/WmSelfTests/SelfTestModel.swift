import Foundation
import WmCore
import WmKernel

extension SelfTest {

    mutating func publicationCoordination() {
        let sequence = LayoutGenerationSequence()
        let coordinator = LayoutPublicationCoordinator(sequence: sequence)
        let writes = HeldTransition.Writes(apply: { _, _, _, _ in }, dispatch: { _, _, _, _ in true }, raise: { _, _ in })
        var ended: [TransitionTermination] = []
        func begin(
            _ kind: TransitionKind, on monitor: MonitorId, now: TimeInterval,
            deadline: TimeInterval = LayoutPublicationCoordinator.transitionDeadline
        ) -> LayoutPublicationCoordinator.Registration {
            coordinator.begin(kind: kind, on: monitor, now: now, deadline: deadline, writes: writes) { ended.append($0) }
                .registration
        }
        let first = begin(.glide, on: 7, now: 0)
        let second = begin(.slide, on: 7, now: 1)
        check(first.operation.id != second.operation.id, "generations are distinct")
        check(!first.operation.isLive && second.operation.isLive, "a newer operation on a monitor supersedes the live one")
        let liveOn7 = coordinator.live(on: 7)
        check(liveOn7.count == 1 && liveOn7[0].operation === second.operation, "one operation is live per monitor")
        check(coordinator.terminate(first.operation, .cancelled) == nil, "the end of a superseded operation is ignored")
        check(ended.isEmpty, "a superseded operation runs no handling")
        let cancelled = coordinator.terminate(second.operation, .cancelled)
        check(cancelled != nil && !second.operation.isLive, "the registry lets go of a live operation and revokes its frames")
        check(ended.isEmpty, "the terminal step itself runs no handling: the kernel runs it once its timer is reclaimed")
        cancelled?.onEnd(.cancelled)
        check(ended == [.cancelled], "the kernel's handling runs once, for the end")
        check(coordinator.terminate(second.operation, .completed) == nil, "a second end is ignored")

        let other = begin(.cover, on: 8, now: 2)
        check(coordinator.live(on: 8).count == 1 && coordinator.live(on: 7).isEmpty, "monitors hold their operations apart")

        let otherCoordinator = LayoutPublicationCoordinator(sequence: sequence)
        let abandoned = otherCoordinator.begin(kind: .glide, on: 9, now: 0, writes: writes) { ended.append($0) }.registration
        check(abandoned.operation.id != other.operation.id, "sequences are shared across coordinators")
        for registration in otherCoordinator.live(on: nil) { _ = otherCoordinator.terminate(registration.operation, .superseded) }
        check(otherCoordinator.live(on: nil).isEmpty && !abandoned.operation.isLive, "ending every operation empties a registry")
        check(otherCoordinator.terminate(abandoned.operation, .cancelled) == nil && ended == [.cancelled],
              "an end after that is ignored")

        coordinator.terminate(other.operation, .completed)?.onEnd(.completed)
        check(ended == [.cancelled, .completed], "a completed operation runs its handling as completed")
        let timed = begin(.glide, on: 9, now: 10, deadline: 2)
        check(coordinator.nextDeadline()?.operation === timed.operation && timed.expiresAt == 12,
              "the deadline is fixed at the start, and the earliest one comes first")
    }

    mutating func insertionAndRemoval() {
        var state = WorkspaceState()
        Model.insert(&state, 1)
        Model.insert(&state, 2)
        Model.insert(&state, 3, Insertion(column: 0, slot: 1, vertical: true))
        check(state.columns == [[1, 3], [2]], "insert stacked into first column")

        Model.remove(&state, 1)
        check(state.columns == [[3], [2]], "remove 1 leaves [3],[2]")
        Model.remove(&state, 3)
        check(state.columns == [[2]], "remove 3 leaves [2]")
    }

    mutating func modelMembershipRules() {
        var state = WorkspaceState()
        Model.insert(&state, 1)
        Model.insert(&state, 2)
        Model.insert(&state, 1)
        check(
            state.columns.flatMap { $0 }.filter { $0 == 1 }.count == 1,
            "H10: inserting a window that is already tiled keeps one copy"
        )
        let before = state
        Model.insert(&state, 1)
        check(state == before, "H10: a duplicate insert leaves the model unchanged")
        var stacked = WorkspaceState(columns: [[1, 2]])
        Model.insert(&stacked, 1, Insertion(column: 0, slot: 1, vertical: true))
        check(
            stacked.columns == [[1, 2]],
            "H10: a duplicate stacked insert leaves the column unchanged"
        )

        var duplicated = WorkspaceState(columns: [[1], [1, 2]])
        Model.remove(&duplicated, 1)
        check(
            !duplicated.columns.contains { $0.contains(1) },
            "H10: removing a window removes every copy of it"
        )
        check(duplicated.columns == [[2]], "H10: removing every copy drops the emptied columns")
        _ = Model.reconcile(&duplicated, [1, 2])
        check(
            duplicated.columns.flatMap { $0 }.filter { $0 == 1 }.count == 1,
            "H10: reconcile after a full removal keeps one copy"
        )
    }

    mutating func groupBoundaryMembership() {
        let policy = LayoutPolicy(visibleColumns: 2)
        var state = WorkspaceState(columns: [[1], [2], [3]])
        let geo = Model.geometry(state, Box(width: 900, height: 600), 0.5)
        let group = Model.groupVisiblePage(
            &state, policy: policy, geometry: geo, viewport: 0, areaWidth: 900
        )
        check(group != nil && state.pageGroups.count == 1, "two leading columns form one group")
        guard group != nil else { return }
        check(Model.groupAtColumn(state, 2) == nil, "the column right after a group is outside it")

        Model.insert(&state, 4, Insertion(column: 2, slot: 0), policy: policy)
        check(Model.groupAtColumn(state, 2) == nil, "a window stacked after a group stays ungrouped")
        Model.insert(&state, 6, Insertion(column: 2, slot: 0, vertical: true), policy: policy)
        check(Model.groupAtColumn(state, 2) == nil, "a row stacked after a group stays ungrouped")
        check(
            state.pageGroups[0].firstColumn == 0 && state.pageGroups[0].columnShares.count == 2,
            "stacking outside the group leaves its extent untouched"
        )

        var shifted = WorkspaceState(columns: [[1], [2]])
        let shiftedGeo = Model.geometry(shifted, Box(width: 900, height: 600), 0.5)
        _ = Model.groupVisiblePage(
            &shifted, policy: policy, geometry: shiftedGeo, viewport: 0, areaWidth: 900
        )
        Model.insert(&shifted, 5, Insertion(column: 0, slot: 0), policy: policy)
        check(shifted.pageGroups.count == 1, "an unjoined column before a group does not dissolve it")
        check(
            shifted.pageGroups[0].firstColumn == 1,
            "an unjoined column inserted before a group shifts the group right"
        )

        var joinedStart = WorkspaceState(columns: [[1], [2]])
        let joinGeo = Model.geometry(joinedStart, Box(width: 900, height: 600), 0.5)
        let joinGroup = Model.groupVisiblePage(
            &joinedStart, policy: LayoutPolicy(visibleColumns: 3),
            geometry: joinGeo, viewport: 0, areaWidth: 900
        )
        Model.insert(
            &joinedStart, 5,
            Insertion(column: 0, slot: 0, group: joinGroup),
            policy: LayoutPolicy(visibleColumns: 3)
        )
        check(
            joinedStart.pageGroups.count == 1
                && joinedStart.pageGroups[0].firstColumn == 0
                && joinedStart.pageGroups[0].columnShares.count == 3,
            "joining at the group start extends the group in place"
        )

        var capped = WorkspaceState(columns: [[1], [2]])
        let cappedGeo = Model.geometry(capped, Box(width: 900, height: 600), 0.5)
        let cappedGroup = Model.groupVisiblePage(
            &capped, policy: policy, geometry: cappedGeo, viewport: 0, areaWidth: 900
        )
        Model.insert(
            &capped, 5,
            Insertion(column: 2, slot: 0, group: cappedGroup),
            policy: policy
        )
        check(capped.pageGroups.count == 1, "a join past the visible-column cap leaves the group alive")
        check(
            capped.pageGroups[0].columnShares.count == 2 && Model.groupAtColumn(capped, 2) == nil,
            "a capped join does not widen the group"
        )
    }

    mutating func groupColumnRemoveBoundaries() {
        let policy = LayoutPolicy(visibleColumns: 2)
        var inside = WorkspaceState(columns: [[1, 2], [3]])
        inside.pageGroups = [
            PageGroup(id: 7, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[0.5, 0.5], [1]])
        ]
        Model.remove(&inside, 2, policy: policy)
        check(inside.pageGroups.count == 1, "removing a stacked window keeps the group")
        check(
            inside.pageGroups[0].firstColumn == 0 && inside.pageGroups[0].rowShares[0] == [1],
            "the emptied stack's row share consolidates onto the survivor"
        )

        var before = WorkspaceState(columns: [[9], [1], [2]])
        before.pageGroups = [
            PageGroup(id: 7, firstColumn: 1, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.remove(&before, 9, policy: policy)
        check(before.pageGroups[0].firstColumn == 0, "removing a whole column before a group shifts it left")

        var stacked = WorkspaceState(columns: [[9, 10], [1], [2]])
        stacked.pageGroups = [
            PageGroup(id: 7, firstColumn: 1, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.remove(&stacked, 10, policy: policy)
        check(
            stacked.pageGroups[0].firstColumn == 1,
            "a half-empty column before a group shifts nothing"
        )
    }

    mutating func groupShareSanitization() {
        let policy = LayoutPolicy(visibleColumns: 2)
        var corrupt = WorkspaceState(columns: [[1, 2], [3, 4]])
        corrupt.pageGroups = [
            PageGroup(id: 7, firstColumn: 0, columnShares: [-0.5, 1.5], rowShares: [[0.5, 0.5], [1]])
        ]
        Model.insert(&corrupt, 5, Insertion(column: 2, slot: 0), policy: policy)
        let shares = corrupt.pageGroups.first?.columnShares ?? [1]
        check(
            shares.allSatisfy { $0 > 0 && $0.isFinite } && abs(shares.reduce(0, +) - 1) < 1e-9,
            "corrupt shares renormalize to a valid distribution"
        )

        let missingRows = WorkspaceState(columns: [[1, 2, 3]], pageGroups: [
            PageGroup(id: 1, firstColumn: 0, columnShares: [1], rowShares: [])
        ])
        var removing = missingRows
        Model.remove(&removing, 1, policy: policy)
        check(removing.columns == [[2, 3]] && Model.groupsValid(removing, policy: policy),
              "removing from a kept stack repairs missing row weights")
        var inserting = missingRows
        Model.insert(&inserting, 4, Insertion(column: 0, slot: 1, vertical: true), policy: policy)
        check(inserting.columns == [[1, 4, 2, 3]] && Model.groupsValid(inserting, policy: policy),
              "inserting into a kept stack repairs missing row weights")

        for bad in [0.0, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            let other = bad == .greatestFiniteMagnitude ? bad : 1
            var state = WorkspaceState(columns: [[1, 2], [3]], pageGroups: [
                PageGroup(id: 1, firstColumn: 0, columnShares: [bad, other], rowShares: [[other, bad], [1]])
            ])
            Model.pruneGroups(&state, policy: policy)
            check(Model.groupsValid(state, policy: policy) && state.pageGroups.count == 1,
                  "invalid or overflowing weights recover without losing the group: \(bad)")
        }

        var rows = WorkspaceState(columns: [[1], [2]])
        let rowsGeo = Model.geometry(rows, Box(width: 900, height: 600), 0.5)
        let rowsGroup = Model.groupVisiblePage(
            &rows, policy: policy, geometry: rowsGeo, viewport: 0, areaWidth: 900
        )
        Model.insert(
            &rows, 3,
            Insertion(column: 1, slot: 1, vertical: true, group: rowsGroup),
            policy: policy
        )
        check(
            rows.pageGroups[0].rowShares[1].count == 2
                && abs(rows.pageGroups[0].rowShares[1].reduce(0, +) - 1) < 1e-9,
            "a row inserted at the stack end splits the donor row"
        )
        Model.remove(&rows, 3, policy: policy)
        check(
            rows.pageGroups[0].rowShares[1] == [1],
            "removing the stack tail restores a single full-height row"
        )
    }

    mutating func displayedPageValidation() {
        let policy = LayoutPolicy(visibleColumns: 2)
        var state = WorkspaceState(columns: [[1, 2, 3]])
        check(Model.displayedPageValid(state, policy: policy), "a nil displayed page counts as valid")
        state.displayedPage = DisplayedPage(anchorWindow: 99, columnCount: 1)
        check(!Model.displayedPageValid(state, policy: policy), "an anchor in no column invalidates the page")
        state.displayedPage = DisplayedPage(anchorWindow: 1, columnCount: 0)
        check(!Model.displayedPageValid(state, policy: policy), "a zero column count is invalid")
        state.displayedPage = DisplayedPage(anchorWindow: 1, columnCount: 3)
        check(!Model.displayedPageValid(state, policy: policy), "a count beyond the visible limit is invalid")
        state = WorkspaceState(columns: [[1], [2], [3]])
        state.displayedPage = DisplayedPage(anchorWindow: 3, columnCount: 2)
        check(!Model.displayedPageValid(state, policy: policy), "a page extending past the last column is invalid")
        state.displayedPage = DisplayedPage(anchorWindow: 1, columnCount: 2)
        check(Model.displayedPageValid(state, policy: policy), "a full-width page at the first column is valid")
    }

    mutating func anchorReplacementClamp() {
        var state = WorkspaceState(columns: [[1, 2, 3]])
        state.displayedPage = DisplayedPage(anchorWindow: 3, columnCount: 1)
        Model.remove(&state, 3, policy: LayoutPolicy())
        check(state.displayedPage?.anchorWindow == 2, "the stack tail reanchors onto the window below it")

        var zero = WorkspaceState(columns: [[1, 2]])
        zero.displayedPage = DisplayedPage(anchorWindow: 1, columnCount: 0)
        Model.remove(&zero, 1, policy: LayoutPolicy())
        check(zero.displayedPage == nil, "a zero-width page is cleared, not reanchored")
    }

    mutating func pruneGroupBoundaries() {
        let policy = LayoutPolicy(visibleColumns: 2)

        var exact = WorkspaceState(columns: [[1], [2], [5]])
        exact.pageGroups = [
            PageGroup(id: 3, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.insert(&exact, 6, Insertion(column: 2, slot: 0), policy: policy)
        check(exact.pageGroups.count == 1, "a group exactly at the visible-column limit survives pruning")

        var wide = WorkspaceState(columns: [[1], [2], [3], [5]])
        wide.pageGroups = [
            PageGroup(id: 4, firstColumn: 0, columnShares: [0.4, 0.3, 0.3], rowShares: [[1], [1], [1]])
        ]
        Model.insert(&wide, 6, Insertion(column: 2, slot: 0), policy: policy)
        check(wide.pageGroups.isEmpty, "a group wider than the visible limit is pruned")

        var degenerate = WorkspaceState(columns: [[1], [2], [3], [5]])
        degenerate.pageGroups = [
            PageGroup(id: 4, firstColumn: 0, columnShares: [0.4, 0.3, 0.3], rowShares: [[1], [1], [1]])
        ]
        Model.remove(&degenerate, 5, policy: policy, preserveDegenerate: true)
        check(degenerate.pageGroups.isEmpty, "preserveDegenerate still drops over-wide groups")

        var legal = WorkspaceState(columns: [[1], [2], [5]])
        legal.pageGroups = [
            PageGroup(id: 4, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.remove(&legal, 5, policy: policy, preserveDegenerate: true)
        check(legal.pageGroups.count == 1, "preserveDegenerate keeps a legal-width group")

        var past = WorkspaceState(columns: [[1], [2], [5]])
        past.pageGroups = [
            PageGroup(id: 8, firstColumn: 2, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.insert(&past, 6, Insertion(column: 2, slot: 0), policy: policy)
        check(past.pageGroups.isEmpty, "a group extending past the last column is pruned")

        var overhang = WorkspaceState(columns: [[1], [2, 3], [5]])
        overhang.pageGroups = [
            PageGroup(id: 8, firstColumn: 1, columnShares: [0.5, 0.25, 0.25], rowShares: [[1], [1], [1]])
        ]
        Model.insert(&overhang, 6, Insertion(column: 0, slot: 0, vertical: true), policy: LayoutPolicy(visibleColumns: 3))
        check(overhang.pageGroups.isEmpty, "an overhanging group is pruned despite its members")

        var empty = WorkspaceState(columns: [[1], [2], [5]])
        empty.pageGroups = [
            PageGroup(id: 6, firstColumn: 0, columnShares: [], rowShares: [])
        ]
        Model.insert(&empty, 7, Insertion(column: 2, slot: 0), policy: policy)
        check(empty.pageGroups.isEmpty, "a group with no column shares is pruned")

        var interior = WorkspaceState(columns: [[1], [2], [5]])
        interior.pageGroups = [
            PageGroup(id: 6, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.insert(
            &interior, 7, Insertion(column: 1, slot: 0), policy: LayoutPolicy(visibleColumns: 3)
        )
        check(interior.pageGroups.isEmpty, "an unjoined interior column dissolves the group")

        var lone = WorkspaceState(columns: [[1], [5]])
        lone.pageGroups = [
            PageGroup(id: 9, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        Model.insert(&lone, 6, Insertion(column: 1, slot: 0), policy: policy)
        check(lone.pageGroups.isEmpty, "a group with fewer than two windows is pruned")

        var ids = WorkspaceState(columns: [[1], [2], [3]])
        ids.pageGroups = [
            PageGroup(id: 41, firstColumn: 0, columnShares: [0.6, 0.4], rowShares: [[1], [1]])
        ]
        Model.insert(&ids, 5, Insertion(column: 2, slot: 0), policy: policy)
        check(ids.nextGroupId == 42, "the next group id advances past surviving ids")

        var top = WorkspaceState(columns: [[1], [2]], pageGroups: [
            PageGroup(id: GroupId.max - 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ], nextGroupId: GroupId.max)
        Model.pruneGroups(&top, policy: policy)
        check(top.pageGroups.map(\.id) == [GroupId.max - 1] && top.nextGroupId == GroupId.max
                && top.audit(policy).isEmpty,
              "a group holding the last id below the top survives pruning: groups \(top.pageGroups.map(\.id)) next \(top.nextGroupId)")

        var exhausted = WorkspaceState(
            columns: [[1], [2], [3], [4]],
            displayedPage: DisplayedPage(anchorWindow: 3, columnCount: 2),
            pageGroups: [
                PageGroup(id: 41, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]]),
                PageGroup(id: GroupId.max, firstColumn: 2, columnShares: [0.5, 0.5], rowShares: [[1], [1]]),
            ],
            nextGroupId: 42
        )
        Model.pruneGroups(&exhausted, policy: policy)
        let exhaustedGroups = exhausted.pageGroups.map(\.id)
        check(exhaustedGroups == [41] && exhausted.nextGroupId == 42
                && exhausted.columns == [[1], [2], [3], [4]]
                && exhausted.displayedPage == DisplayedPage(anchorWindow: 3, columnCount: 2)
                && exhausted.audit(policy).isEmpty,
              "pruning drops only the group whose id leaves no next id: groups \(exhaustedGroups) next \(exhausted.nextGroupId) page \(String(describing: exhausted.displayedPage))")
    }

    mutating func nearestInsertionTieBreak() {
        let state = WorkspaceState(columns: [[1], [2]])
        let boxes: [WindowId: Box] = [
            1: Box(x: 0, y: 0, width: 10, height: 10),
            2: Box(x: 20, y: 0, width: 10, height: 10),
        ]
        let plan = Model.planInsertion(
            state, boxes, Point(x: 15, y: 5), dropArea: Box(x: 0, y: 0, width: 30, height: 10)
        )
        check(plan?.referenceColumn == 0, "an exact distance tie keeps the first-scanned window")
    }

    mutating func reconstructColumnTolerance() {
        let boxes: [WindowId: Box] = [
            1: Box(x: 0, y: 200, width: 100, height: 100),
            2: Box(x: 1, y: 0, width: 100, height: 100),
        ]
        let state = Model.reconstruct(boxes, 0)
        check(state.columns.count == 1, "an x gap of exactly 1 pt stacks into one column")
        check(state.columns[0] == [2, 1], "the stack order follows y, not x, inside the tolerance")

        let jittered: [WindowId: Box] = [
            1: Box(x: 0, y: 12, width: 100, height: 100),
            2: Box(x: 0.75, y: 19, width: 100, height: 100),
            3: Box(x: 1.25, y: 1, width: 100, height: 100),
        ]
        check(
            Model.reconstruct(jittered, 0).columns == [[3, 1, 2]],
            "three windows with x inside a quarter width stack in y order, whatever their x jitter"
        )
    }

    mutating func stackedGeometryGaps() {
        let state = WorkspaceState(columns: [[1, 2]])
        let area = Box(x: 0, y: 0, width: 400, height: 100)
        let geo = Model.geometry(state, area, 1.0, rowGap: 10)
        check(
            near(geo.boxes[1]!.height, 45) && near(geo.boxes[2]!.height, 45),
            "two rows split the area minus one gap"
        )
        check(near(geo.boxes[2]!.y, 55), "the second row starts after the first row plus the gap")
        let custom = Model.geometry(state, area, columnWidths: [1.0], rowGap: 10)
        check(
            near(custom.boxes[1]!.height, 45) && near(custom.boxes[2]!.y, 55),
            "explicit column widths keep the same gap math"
        )
    }

    mutating func boxGeometryPredicates() {
        let area = Box(x: 100, y: 100, width: 200, height: 200)
        check(
            Box(x: 0, y: 0, width: 50, height: 50).clamped(into: area) == Box(x: 100, y: 100, width: 50, height: 50),
            "clamped pulls an out-of-area origin to the area origin, size preserved"
        )
        check(
            Box(x: 400, y: 400, width: 50, height: 50).clamped(into: area)
                == Box(x: 250, y: 250, width: 50, height: 50),
            "clamped caps at the area's far edge"
        )
        check(
            Box(x: 0, y: 0, width: 500, height: 500).clamped(into: area)
                == Box(x: 100, y: 100, width: 500, height: 500),
            "an oversized box degenerates to the area origin (size kept)"
        )
        check(
            Box(x: 100, y: 0, width: 50, height: 9999).clamped(into: area)
                == Box(x: 100, y: 100, width: 50, height: 9999),
            "clamping is per-axis"
        )
        check(
            Box(x: 50, y: 0, width: 100, height: 10).visibleWithinWidth(of: area),
            "a box crossing the left edge is visible"
        )
        check(
            Box(x: 250, y: 0, width: 100, height: 10).visibleWithinWidth(of: area),
            "a box crossing the right edge is visible"
        )
        check(
            !Box(x: 100, y: 0, width: 200, height: 10).visibleWithinWidth(of: Box(x: 300, y: 0, width: 100, height: 10)),
            "a box exactly abutting both edges is not visible"
        )
        check(
            Box(x: 0, y: 0, width: 10, height: 10).insetBy(4) == Box(x: 4, y: 4, width: 2, height: 2),
            "insetBy shrinks all sides"
        )
        check(
            Box(x: 0, y: 0, width: 10, height: 10).insetBy(-5) == Box(x: -5, y: -5, width: 20, height: 20),
            "a negative inset expands"
        )
        check(
            Box(x: 0, y: 0, width: 10, height: 10).insetBy(6)
                == Box(x: 6, y: 6, width: 0, height: 0),
            "an inset past half the extent degenerates to an empty box"
        )
    }

    mutating func insertionPlanning() {
        let state = WorkspaceState(columns: [[1], [2]])
        let boxes: [WindowId: Box] = [
            1: Box(x: 0, y: 0, width: 50, height: 100),
            2: Box(x: 50, y: 0, width: 50, height: 100),
        ]

        let left = Model.planInsertion(state, boxes, Point(x: 1, y: 50))
        check(left != nil && !left!.vertical && left!.column == 0, "left triangle inserts column before")

        let right = Model.planInsertion(state, boxes, Point(x: 49, y: 50))
        check(right != nil && !right!.vertical && right!.column == 1, "right triangle inserts column after")

        let top = Model.planInsertion(state, boxes, Point(x: 25, y: 1))
        check(top != nil && top!.vertical && top!.column == 0 && top!.slot == 0, "top triangle stacks before")

        let bottom = Model.planInsertion(state, boxes, Point(x: 25, y: 99))
        check(bottom != nil && bottom!.vertical && bottom!.column == 0 && bottom!.slot == 1, "bottom triangle stacks after")

        let flat = WorkspaceState(columns: [[5]])
        let flatBoxes: [WindowId: Box] = [5: Box(x: 0, y: 0, width: 100, height: 50)]
        let flatCenter = Model.planInsertion(flat, flatBoxes, Point(x: 50, y: 25))
        check(flatCenter != nil && !flatCenter!.vertical && flatCenter!.column == 1,
              "wide box exact center splits horizontally to the right")
        let flatLeft = Model.planInsertion(flat, flatBoxes, Point(x: 20, y: 25))
        check(flatLeft != nil && !flatLeft!.vertical && flatLeft!.column == 0,
              "wide box left normalized triangle splits left")
        let flatTop = Model.planInsertion(flat, flatBoxes, Point(x: 50, y: 10))
        check(flatTop != nil && flatTop!.vertical && flatTop!.slot == 0,
              "wide box top normalized triangle stacks above")

        let center = Model.planInsertion(state, boxes, Point(x: 25, y: 50))
        check(center != nil && !center!.vertical && center!.column == 1,
              "exact center splits horizontally to the right")
        let onDiagonal = Model.planInsertion(state, boxes, Point(x: 5, y: 10))
        check(onDiagonal != nil && !onDiagonal!.vertical && onDiagonal!.column == 0,
              "normalized top-left diagonal tie breaks horizontal (left)")
        let leftTriangle = Model.planInsertion(state, boxes, Point(x: 10, y: 30))
        check(leftTriangle != nil && !leftTriangle!.vertical && leftTriangle!.column == 0,
              "inside the left normalized triangle splits horizontally")
        let topTriangle = Model.planInsertion(state, boxes, Point(x: 25, y: 20))
        check(topTriangle != nil && topTriangle!.vertical && topTriangle!.slot == 0,
              "inside the top normalized triangle stacks before even on a tall pane")

        check(Model.planInsertion(state, boxes, Point(x: 200, y: 200)) == nil, "point outside plans nothing")

        let gapped: [WindowId: Box] = [
            1: Box(x: 0, y: 0, width: 45, height: 100),
            2: Box(x: 55, y: 0, width: 45, height: 100),
        ]
        let dropArea = Box(x: 0, y: 0, width: 100, height: 100)
        let gap = Model.planInsertion(state, gapped, Point(x: 50, y: 50), dropArea: dropArea)
        check(gap != nil && !gap!.vertical && gap!.column == 1, "gap inside drop area snaps to the nearest pane's edge")

        check(
            Model.planInsertion(state, boxes, Point(x: 200, y: 200), dropArea: dropArea) == nil,
            "point outside the drop area plans nothing"
        )
    }

    mutating func removalPlanning() {
        let state = WorkspaceState(columns: [[1], [2], [3]])
        let planned = Model.planRemoval(state, 2)

        check(planned.columns == [[1], [3]], "removal plan closes the dragged window's gap")
        check(state.columns == [[1], [2], [3]], "removal planning leaves the source state untouched")
    }

    mutating func movePlanning() {
        let state = WorkspaceState(
            columns: [[1], [2]],
            displayedPage: DisplayedPage(anchorWindow: 1, columnCount: 2),
            pageGroups: [
                PageGroup(id: 7, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
            ]
        )
        let boxes: [WindowId: Box] = [
            1: Box(x: 0, y: 0, width: 50, height: 100),
            2: Box(x: 50, y: 0, width: 50, height: 100),
        ]
        let dropArea = Box(x: 0, y: 0, width: 100, height: 100)

        let moved = Model.planMove(state, 1, boxes, Point(x: 75, y: 20), dropArea: dropArea)
        check(moved?.columns == [[1, 2]], "move plan stacks the dragged window onto the target")
        check(moved?.pageGroups.isEmpty == true, "moving a page member dissolves the old profile")
        check(moved?.displayedPage == DisplayedPage(anchorWindow: 2, columnCount: 1),
            "move repairs the displayed page anchor")
        check(state.columns == [[1], [2]], "move planning leaves the source state untouched")
        check(state.pageGroups.first?.id == 7, "move planning leaves source profiles untouched")

        check(
            Model.planMove(state, 1, boxes, Point(x: 200, y: 200), dropArea: dropArea) == nil,
            "drop outside the area plans no move"
        )

        check(
            Model.planMove(state, 1, [:], Point(x: 50, y: 50), dropArea: dropArea) == nil,
            "an unresolved in-area move on a non-empty workspace is rejected, not appended"
        )
        let seeded = Model.planMove(
            WorkspaceState(columns: []),
            1,
            [:],
            Point(x: 50, y: 50),
            dropArea: Box(x: 0, y: 0, width: 100, height: 100)
        )
        check(seeded?.columns == [[1]], "the same unresolved move on an empty workspace seeds the first column")

        var negative = WorkspaceState(columns: [[7]])
        Model.insert(&negative, 9, Insertion(column: -1, slot: 0, vertical: false))
        check(negative.columns == [[7], [9]], "negative column falls back to a fresh end column")
        var negativeSlot = WorkspaceState(columns: [[7]])
        Model.insert(&negativeSlot, 9, Insertion(column: 0, slot: -3, vertical: true))
        check(negativeSlot.columns == [[7], [9]], "negative slot falls back to a fresh end column")

        var degenerate = WorkspaceState(
            columns: [[5], []],
            displayedPage: DisplayedPage(anchorWindow: 5, columnCount: 1)
        )
        Model.remove(&degenerate, 5)
        check(degenerate.displayedPage == nil, "an empty repair column loses the displayed page instead of crashing")

        let corrupt = WorkspaceState(
            columns: [[1], [2]],
            pageGroups: [PageGroup(id: 1, firstColumn: -1, columnShares: [0.5, 0.5], rowShares: [[1], [1]])]
        )
        let safeWidths = Model.applyGroupColumnWidths(
            corrupt,
            policy: LayoutPolicy(visibleColumns: 2),
            widths: [0.5, 0.5],
            gapFraction: 0.0
        )
        check(safeWidths == [0.5, 0.5], "a group with a negative first column claims no widths")

        let single = WorkspaceState(columns: [[1]])
        let only = Model.planMove(
            single,
            1,
            [1: Box(x: 0, y: 0, width: 100, height: 100)],
            Point(x: 50, y: 50),
            dropArea: Box(x: 0, y: 0, width: 100, height: 100)
        )
        check(only?.columns == [[1]], "dragging the only window keeps a single column")
    }

    mutating func reconcileAndGeometry() {
        var damaged = WorkspaceState(columns: [[1, 2, 1], [1], [3, 2]])
        damaged.displayedPage = DisplayedPage(anchorWindow: 1, columnCount: 2)
        let repaired = Model.reconcile(&damaged, [1, 2, 3, 1])
        check(damaged.displayedPage?.anchorWindow == 1, "removing a duplicate keeps the live page anchor")
        check(repaired.isEmpty && damaged.columns == [[1, 2], [3]],
              "reconcile retains the first slot of each live window without reporting additions")

        var failures = 0
        for layout in 0..<27 {
            var columns: [[WindowId]] = []
            for (id, divisor) in [(1, 1), (2, 3), (3, 9)] {
                columns += Array(repeating: [WindowId(id)], count: layout / divisor % 3)
            }
            for mask in 0..<8 {
                let wanted = (1...3).filter { mask & (1 << ($0 - 1)) != 0 }.map { WindowId($0) }
                var sample = WorkspaceState(columns: columns)
                let additions = Model.reconcile(&sample, wanted + wanted)
                let result = sample.columns.flatMap { $0 }
                let snapshot = sample
                let repeated = Model.reconcile(&sample, wanted)
                if result.sorted() != wanted || additions != wanted.filter({ !columns.joined().contains($0) })
                    || !repeated.isEmpty || sample != snapshot {
                    failures += 1
                }
            }
        }
        check(failures == 0, "reconcile membership, additions and idempotence: \(failures)/216 failures")
        var state = WorkspaceState(columns: [[1, 2], [3]], viewport: 0)
        let added = Model.reconcile(&state, [2, 3, 4])
        check(added == [4], "reconcile returns added ids")
        check(state.columns == [[2], [3], [4]], "reconcile drops 1, appends 4")

        let geometry = Model.geometry(state, Box(width: 1000, height: 600), 0.5)
        check(near(geometry.contentWidth, 1500), "contentWidth = 3 columns * 500")
        check(near(geometry.boxes[2]!.width, 500), "column width halves the area")
        check(near(geometry.boxes[4]!.x, 1000), "third column starts at x=1000")
    }

    mutating func reconcilePlansAfterRemovingStaleColumns() {
        var state = WorkspaceState(columns: [[1], [2]])
        let boxes: [WindowId: Box] = [
            2: Box(x: 500, y: 0, width: 500, height: 800),
        ]

        _ = Model.reconcile(&state, [2, 3]) { current, id in
            guard id == 3 else { return nil }
            return Model.planInsertion(current, boxes, Point(x: 750, y: 10))
        }

        check(state.columns == [[3, 2]], "planner sees post-removal state: 3 stacks onto 2")
    }

    mutating func geometryReconstruction() {
        let state = Model.reconstruct(
            [
                1: Box(x: -500, y: 0, width: 500, height: 400),
                2: Box(x: -500, y: 400, width: 500, height: 400),
                3: Box(x: 0, y: 0, width: 500, height: 800),
            ],
            0
        )
        check(state.columns == [[1, 2], [3]], "off-left windows form a stacked column")
        check(near(state.viewport, 500), "viewport reveals the off-left column")
    }

    mutating func viewportNavigation() {
        check(near(Model.clampViewport(-10, 1500, 1000), 0), "clamp floors at 0")
        check(near(Model.clampViewport(900, 1500, 1000), 500), "clamp caps at content-area")

        let next = Model.panViewport(0, 500, 1000, 1, 0.5)
        check(next != nil && near(next!, 500), "pan advances one column step")
        let gappedNext = Model.panViewport(0, 1000, 1000, 1, 0.5, columnGap: 5)
        check(gappedNext != nil && near(gappedNext!, 505), "pan includes Hyprland's inner gap")
        check(Model.panViewport(500, 500, 1000, 1, 0.5) == nil, "pan right at edge returns nil")
        check(Model.panViewport(0, 500, 1000, -1, 0.5) == nil, "pan left at edge returns nil")

        check(
            Model.pageFirstColumn(2, 4, visibleColumns: 2, direction: 1) == 1,
            "rightward page selection right-aligns the focused column"
        )
        check(
            Model.pageFirstColumn(2, 4, visibleColumns: 2, direction: -1) == 2,
            "leftward page selection left-aligns the focused column"
        )
        check(
            Model.pageFirstColumn(4, 5, visibleColumns: 2, direction: 1) == 3,
            "last page clamps to the final complete page"
        )

        let aligned = Model.alignBoxToPixels(Box(x: 0.4, y: 1.6, width: 10.2, height: 20.2))
        check(aligned == Box(x: 0, y: 2, width: 11, height: 20), "pixel alignment preserves rounded edges")
        check(
            Model.intersectsViewport(Box(x: 500, y: 0, width: 500, height: 100), 0, 1000),
            "box inside the viewport intersects"
        )
        check(
            !Model.intersectsViewport(Box(x: 1000, y: 0, width: 500, height: 100), 0, 1000),
            "box starting at the right edge is outside"
        )
    }

    mutating func groupModelParity() {
        let policy = LayoutPolicy(visibleColumns: 2)
        var state = WorkspaceState(columns: [[1, 2], [3]])
        let initial = Model.geometry(state, Box(width: 1000, height: 600), 0.5)
        let group = Model.groupVisiblePage(
            &state,
            policy: policy,
            geometry: initial,
            viewport: 0,
            areaWidth: 1000
        )
        check(group != nil && state.pageGroups.count == 1, "visible page forms one profile")
        check(Model.groupsValid(state, policy: policy), "new page profile is valid")
        check(state.pageGroups[0].columnShares == [0.5, 0.5], "equal columns keep equal shares")
        check(state.pageGroups[0].rowShares[0] == [0.5, 0.5], "equal rows keep equal shares")

        state.pageGroups[0].columnShares = [0.25, 0.75]
        state.pageGroups[0].rowShares[0] = [1.0 / 3.0, 2.0 / 3.0]
        let widths = Model.applyGroupColumnWidths(
            state,
            policy: policy,
            widths: [0.5, 0.5],
            gapFraction: 0
        )
        let heights = Model.groupRowHeights(state, policy: policy, gapFraction: 0)
        let resized = Model.geometry(
            state,
            Box(width: 1000, height: 600),
            columnWidths: widths,
            rowHeights: heights
        )
        check(near(resized.boxes[1]!.width, 250), "profile column width is applied")
        check(near(resized.boxes[3]!.width, 750), "second profile column width is applied")
        check(near(resized.boxes[1]!.height, 200), "profile row height is applied")
        check(near(resized.boxes[2]!.height, 400), "second profile row height is applied")

        let vertical = Model.planInsertion(state, resized.boxes, Point(x: 125, y: 10))
        check(vertical?.vertical == true && vertical?.group == group, "group metadata follows vertical insertion")
        Model.insert(&state, 4, vertical, policy: policy)
        check(state.columns[0].count == 3, "vertical group insertion adds one row")
        check(state.pageGroups[0].rowShares[0].count == 3, "row profile splits with insertion")
        check(Model.groupsValid(state, policy: policy), "profile remains valid after row insert")
        Model.remove(&state, 4, policy: policy)
        check(Model.groupsValid(state, policy: policy), "profile remains valid after row removal")

        var overlapping = WorkspaceState(columns: [[10], [11], [12]], nextGroupId: 3)
        overlapping.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]]),
            PageGroup(id: 2, firstColumn: 1, columnShares: [0.7, 0.3], rowShares: [[1], [1]]),
        ]
        check(Model.groupsValid(overlapping, policy: policy), "overlapping ranges are independently valid")
        let preferred = Model.applyGroupColumnWidths(
            overlapping,
            policy: policy,
            widths: [0.5, 0.5, 0.5],
            gapFraction: 0,
            preferredGroup: 2
        )
        check(near(preferred[0], 0.5) && near(preferred[1], 0.7) && near(preferred[2], 0.3),
            "preferred overlapping profile wins")
        let ordinary = Model.applyGroupColumnWidths(
            overlapping,
            policy: policy,
            widths: [0.5, 0.5, 0.5],
            gapFraction: 0,
            ordinaryOnly: true
        )
        check(ordinary == [0.5, 0.5, 0.5], "mixed page keeps ordinary widths")

        var displayed = WorkspaceState(
            columns: [[20], [21], [22], [23], [24]],
            displayedPage: DisplayedPage(anchorWindow: 22, columnCount: 2)
        )
        Model.remove(&displayed, 20, policy: policy)
        check(displayed.displayedPage?.anchorWindow == 22, "earlier removal keeps displayed page anchor")
        Model.remove(&displayed, 22, policy: policy)
        check(displayed.displayedPage?.anchorWindow == 23, "anchor removal repairs displayed page locally")

        var summit = WorkspaceState(columns: [[40], [41], [42], [43]], nextGroupId: GroupId.max - 1)
        let summitGeometry = Model.geometry(summit, Box(width: 1000, height: 600), 0.5)
        let minted = Model.groupVisiblePage(
            &summit, policy: policy, geometry: summitGeometry, viewport: 0, areaWidth: 1000
        )
        check(minted == GroupId.max - 1 && summit.nextGroupId == GroupId.max
                && Model.groupsValid(summit, policy: policy),
              "the last id below the top is minted, leaving the next id at the top: minted \(String(describing: minted)) next \(summit.nextGroupId)")
        let unminted = Model.groupVisiblePage(
            &summit, policy: policy, geometry: summitGeometry, viewport: 1000, areaWidth: 1000
        )
        let summitGroups = summit.pageGroups.map(\.id)
        check(unminted == nil && summitGroups == [GroupId.max - 1]
                && summit.nextGroupId == GroupId.max && Model.groupsValid(summit, policy: policy),
              "a page that finds no id left below the top gets none, and the profile minted before it stays: minted \(String(describing: unminted)) groups \(summitGroups) next \(summit.nextGroupId)")
        let refound = Model.groupVisiblePage(
            &summit, policy: policy, geometry: summitGeometry, viewport: 0, areaWidth: 1000
        )
        let refoundGroups = summit.pageGroups.map(\.id)
        check(refound == minted && refoundGroups == summitGroups && summit.nextGroupId == GroupId.max,
              "a page that already holds a profile keeps returning it when no id is left to mint: found \(String(describing: refound)) groups \(refoundGroups) next \(summit.nextGroupId)")

        var zero = WorkspaceState(columns: [[50], [51], [52], [53]], nextGroupId: 0)
        let zeroGeometry = Model.geometry(zero, Box(width: 1000, height: 600), 0.5)
        let atZero = Model.groupVisiblePage(
            &zero, policy: policy, geometry: zeroGeometry, viewport: 0, areaWidth: 1000
        )
        check(atZero == nil && zero.pageGroups.isEmpty && zero.nextGroupId == 0,
              "no id below one is minted either: minted \(String(describing: atZero)) groups \(zero.pageGroups.count) next \(zero.nextGroupId)")

        check(near(Model.snapSplitShare(0.26), 0.25), "quarter split snaps")
        check(near(Model.snapSplitShare(0.34), 1.0 / 3.0), "third split snaps")
        check(near(Model.snapSplitShare(0.4), 0.4), "non-guide split tracks pointer")

        let gap = 5.0
        let gapFraction = gap / 1000
        let pageWidth = (1 - gapFraction) / 2
        let gappedGeometry = Model.geometry(
            WorkspaceState(columns: [[30], [31], [32]]),
            Box(width: 1000, height: 600),
            columnWidths: [pageWidth, pageWidth, pageWidth],
            columnGap: gap,
            rowGap: gap
        )
        let first = Model.alignBoxToPixels(gappedGeometry.boxes[30]!)
        let second = Model.alignBoxToPixels(gappedGeometry.boxes[31]!)
        check(second.x + second.width == 1000, "two columns plus gap exactly fill viewport")
        check(first.width + (second.x - first.x - first.width) + second.width == 1000,
            "shared rounded edges preserve page width")
    }

    mutating func extendedGroupParity() {
        let policy = LayoutPolicy(visibleColumns: 2)

        var overlapping = WorkspaceState(
            columns: [[1], [2], [3]],
            pageGroups: [
                PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]]),
                PageGroup(id: 2, firstColumn: 1, columnShares: [0.7, 0.3], rowShares: [[1], [1]]),
            ],
            nextGroupId: 3
        )
        let selected = Model.pageForColumn(overlapping, policy: policy, column: 2, direction: 1)
        check(selected == DisplayedPage(anchorWindow: 2, columnCount: 2),
            "page navigation selects the overlapping trailing range")
        check(selected.flatMap { Model.profileForPage(overlapping, $0) } == 2,
            "page navigation selects the exact overlapping profile")

        Model.insert(
            &overlapping,
            4,
            Insertion(column: 1, slot: 1, vertical: true, referenceSlot: 0),
            policy: policy
        )
        check(overlapping.pageGroups.count == 2, "vertical insert updates every overlapping profile")
        check(overlapping.pageGroups[0].rowShares[1].count == 2,
            "left profile row shares follow insertion")
        check(overlapping.pageGroups[1].rowShares[0].count == 2,
            "right profile row shares follow insertion")
        check(Model.groupsValid(overlapping, policy: policy), "overlapping profiles remain valid")

        var horizontal = WorkspaceState(
            columns: [[1], [2], [3]],
            pageGroups: [
                PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]]),
                PageGroup(id: 2, firstColumn: 1, columnShares: [0.7, 0.3], rowShares: [[1], [1]]),
            ],
            nextGroupId: 3
        )
        Model.insert(
            &horizontal,
            4,
            Insertion(column: 1, vertical: false, group: 1, referenceColumn: 0),
            policy: policy
        )
        check(horizontal.columns == [[1], [2], [4], [3]],
            "full page insertion starts a following page")
        check(horizontal.pageGroups.count == 1 && horizontal.pageGroups[0].id == 1,
            "only the affected overlapping profile survives")
        check(Model.groupsValid(horizontal, policy: policy), "horizontal insertion keeps profiles valid")

        var oversized = WorkspaceState(
            columns: [[1], [2], [3]],
            pageGroups: [
                PageGroup(
                    id: 1,
                    firstColumn: 0,
                    columnShares: [0.3, 0.3, 0.4],
                    rowShares: [[1], [1], [1]]
                )
            ]
        )
        check(!Model.groupsValid(oversized, policy: policy), "oversized page profile is invalid")
        Model.pruneGroups(&oversized, policy: policy)
        check(oversized.pageGroups.isEmpty, "policy prunes oversized profiles")

        let three = WorkspaceState(columns: [[10], [11], [12]])
        let unequal = Model.geometry(
            three,
            Box(width: 1000, height: 600),
            columnWidths: [0.25, 0.5, 0.25]
        )
        check(near(unequal.boxes[10]!.x, 0) && near(unequal.boxes[11]!.x, 250),
            "per-column geometry accumulates unequal widths")
        check(near(unequal.boxes[12]!.x, 750) && near(unequal.boxes[12]!.width, 250),
            "last unequal column lands at the accumulated x")

        var resized = WorkspaceState(
            columns: [[20], [21]],
            pageGroups: [
                PageGroup(id: 8, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
            ]
        )
        check(Model.resizeGroupBoundary(
            &resized,
            group: 8,
            horizontal: true,
            localColumn: 0,
            boundary: 0,
            deltaPixels: 160,
            area: Box(width: 1000, height: 600),
            gap: 0,
            snap: true
        ), "group boundary resize changes shares")
        check(near(resized.pageGroups[0].columnShares[0], 2.0 / 3.0),
            "resize uses plugin magnetic snapping")

        var liveResized = WorkspaceState(
            columns: [[20], [21]],
            pageGroups: [
                PageGroup(id: 9, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
            ]
        )
        check(Model.resizeGroupBoundary(
            &liveResized,
            group: 9,
            horizontal: true,
            localColumn: 0,
            boundary: 0,
            deltaPixels: 14,
            area: Box(width: 1000, height: 600),
            gap: 0,
            snap: false
        ), "live boundary resize applies small deltas")
        check(near(liveResized.pageGroups[0].columnShares[0], 0.514),
            "live resize tracks the pointer continuously (no detent freeze)")
        var liveWide = WorkspaceState(
            columns: [[20], [21]],
            pageGroups: [
                PageGroup(id: 10, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
            ]
        )
        _ = Model.resizeGroupBoundary(
            &liveWide,
            group: 10,
            horizontal: true,
            localColumn: 0,
            boundary: 0,
            deltaPixels: 160,
            area: Box(width: 1000, height: 600),
            gap: 0,
            snap: false
        )
        check(near(liveWide.pageGroups[0].columnShares[0], 0.66),
            "live resize leaves the guide share raw (0.5+0.16, not 2/3)")

        let mixedGeometry = Model.geometry(
            WorkspaceState(columns: [[30], [31], [32], [33]]),
            Box(width: 1000, height: 600),
            columnWidths: [0.496, 0.496, 0.496, 0.496],
            columnGap: 8,
            rowGap: 8
        )
        let mixedPage = Model.pageAtViewport(
            WorkspaceState(columns: [[30], [31], [32], [33]]),
            policy: policy,
            geometry: mixedGeometry,
            viewport: 504,
            areaWidth: 1000,
            direction: 1
        )
        check(mixedPage == DisplayedPage(anchorWindow: 31, columnCount: 2),
            "one-column scroll does not skip a profile boundary")
    }

    mutating func overviewPlanning() {
        let one = OverviewModel.plan(1000, 800, 1, 0)
        check(near(one.scale, 0.9), "single card uses maximum scale")
        check(!one.scrollable, "plan never scrolls")
        check(near(one.workspaceCards[0].x, 50), "card centered horizontally")
        check(near(one.workspaceCards[0].y, 40), "card centered vertically")

        let three = OverviewModel.plan(1000, 800, 3, 1)
        check(near(three.scale, 1.0 / 3.0), "three cards fit by thirds")
        check(!three.scrollable, "three cards never scroll")
        check(near(three.workspaceCards[0].y, 0), "first card flush to top")
        check(near(three.workspaceCards[1].y, 800.0 / 3.0), "cards stack top to bottom")
        check(
            near(three.workspaceCards[2].y + three.workspaceCards[2].height, 800),
            "last card flush to bottom"
        )

        let contentPlan = OverviewModel.planContent(
            1000,
            800,
            [Box(width: 2000, height: 800), Box(width: 1000, height: 800)],
            0
        )
        check(!contentPlan.scrollable, "content plan never scrolls")
        check(near(contentPlan.workspaceCards[0].y, 40), "content card 0 centered")
        check(near(contentPlan.workspaceCards[0].width, 900), "wide workspace keeps aspect")
        check(near(contentPlan.workspaceCards[0].height, 360), "shared scale fixes height")
        check(near(contentPlan.workspaceCards[1].width, 450), "narrow workspace half width")
        check(near(contentPlan.workspaceCards[1].height, 360), "equal heights across workspaces")
        check(near(contentPlan.workspaceCards[1].y, 400), "cards stacked with centering")
        check(
            near(contentPlan.workspaceCards[1].y + contentPlan.workspaceCards[1].height, 760),
            "stack ends before the bottom edge"
        )

        let below = OverviewModel.transition(three, 1000, 800, -1, 0)
        check(below.workspaceCards.first?.y == 0, "a negative active workspace starts on the first card")
        for fraction in [0.01, .nan] {
            let layout = OverviewModel.sidebarLayout(
                panelWidth: 1000, panelHeight: 800, sidebarFraction: fraction, presented: 1,
                monitors: [Self.isolatedDisplay(2, x: 1000)])
            check(layout.slices.isEmpty && layout.main.width == 1000,
                  "an unusable sidebar leaves the full panel to the main view")
        }
        for scale in [0.0, -1.0, .nan, .infinity] {
            let plan = OverviewModel.planContent(1000, 800, [Box(width: 500, height: 500)], 0, scale)
            check(plan.workspaceCards.isEmpty && plan.scale == 0, "invalid overview scale: \(scale)")
        }
        let closed = OverviewModel.transition(three, 1000, 800, 1, 0.0)
        check(near(closed.workspaceCards[1].x, 0), "closed card covers output")
        check(near(closed.workspaceCards[1].y, 0), "active card at origin when closed")
        check(near(closed.workspaceCards[1].width, 1000), "closed card is full width")
        check(near(closed.workspaceCards[0].y, -800), "card above slides off")
        let opened = OverviewModel.transition(three, 1000, 800, 1, 1.0)
        check(near(opened.workspaceCards[1].y, three.workspaceCards[1].y), "opened plan matches final")

        let contentCard = OverviewModel.contentCard(
            Box(x: 100, y: 50, width: 510, height: 410),
            800,
            1000,
            ContentInsets(top: 10, right: 10, bottom: 10, left: 10)
        )
        check(near(contentCard.x, 105), "contentCard respects left inset")
        check(near(contentCard.y, 55), "contentCard respects top inset")
        check(near(contentCard.width, 500), "contentCard keeps content width")
        check(near(contentCard.height, 400), "contentCard keeps content height")

        let visual = OverviewModel.visualContentBox(
            Box(x: 500, y: 0, width: 500, height: 800),
            Box(x: -500, y: 20, width: 500, height: 800),
            Box(x: -490, y: 25, width: 480, height: 790)
        )
        check(near(visual.x, 510), "visualContentBox maps x delta")
        check(near(visual.y, 5), "visualContentBox maps y delta")
        check(near(visual.width, 480), "visualContentBox uses current size")
        check(near(visual.height, 790), "visualContentBox uses current size")

        let mapped = OverviewModel.mapContentBox(
            Box(x: 250, y: 200, width: 500, height: 400),
            800,
            1500,
            Box(x: 500, y: 0, width: 500, height: 800)
        )
        check(near(mapped.x, 250 + 500.0 / 3.0), "mapContentBox scales x")
        check(near(mapped.width, 500.0 / 3.0), "mapContentBox scales width")
        check(near(mapped.height, 800.0 / 3.0), "mapContentBox scales height")

        let heightConstrained = OverviewModel.mapContentBox(
            Box(x: 0, y: 0, width: 500, height: 200),
            800,
            1000,
            Box(x: 0, y: 0, width: 1000, height: 800)
        )
        check(near(heightConstrained.x, 125), "height-constrained card centers x")
        check(near(heightConstrained.y, 0), "height-constrained card pins y")
        check(near(heightConstrained.width, 250), "height-constrained card scales x")
        check(near(heightConstrained.height, 200), "height-constrained card scales y")
    }
}
