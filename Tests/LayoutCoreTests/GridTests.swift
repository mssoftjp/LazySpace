import CoreGraphics
import XCTest
@testable import LayoutCore

/// `max-columns`: windows in their order, at most N to a row.
final class GridTests: XCTestCase {
    let area = CGRect(x: 0, y: 25, width: 1920, height: 1055)
    func ids(_ n: Int) -> [WindowID] { (1...n).map { WindowID(UInt32($0)) } }
    func options(_ columns: Int?) -> PlannerOptions {
        var options = PlannerOptions()
        options.maxColumns = columns
        return options
    }

    /// Rows of window IDs, top to bottom, each left to right.
    func rows(_ plan: Plan) -> [[WindowID]] {
        let byRow = Dictionary(grouping: plan.rects, by: { $0.value.minY })
        return byRow.keys.sorted().map { y in byRow[y]!.sorted { $0.value.minX < $1.value.minX }.map(\.key) }
    }

    func testRowsHoldAtMostTheMaximumInOrder() {
        let w = ids(9)
        // The short row goes on top.
        let cases: [(Int, Int, [[Int]])] = [(4, 4, [[1, 2, 3, 4]]), (4, 5, [[1], [2, 3, 4, 5]]), (4, 9, [[1], [2, 3, 4, 5], [6, 7, 8, 9]]),
                                           (1, 5, [[1], [2], [3], [4], [5]]), (3, 2, [[1, 2]]), (2, 3, [[1], [2, 3]]), (2, 5, [[1], [2, 3], [4, 5]]),
                                           (3, 5, [[1, 2], [3, 4, 5]]), (3, 7, [[1], [2, 3, 4], [5, 6, 7]])]
        for (columns, count, expected) in cases {
            guard case .fits(let plan) = Planner.initial(for: Array(w.prefix(count)), in: area, constraints: [:], options: options(columns))
            else { return XCTFail("\(columns) \(count)") }
            XCTAssertEqual(rows(plan), expected.map { $0.map { WindowID(UInt32($0)) } }, "\(columns) \(count)")
            XCTAssertFalse(plan.folded)
            XCTAssertEqual(plan.rows, expected.count)
        }
    }

    func testFewerColumnsOnlyForActualMinimums() {
        let laptop = CGRect(x: 0, y: 33, width: 1470, height: 923)
        let w = ids(4)
        let apps = Dictionary(uniqueKeysWithValues: w.map { ($0, SizeKnowledge.known(CGSize(width: 500, height: 300))) })
        guard case .fits(let plan) = Planner.initial(for: w, in: laptop, constraints: apps, options: options(4)) else { return XCTFail() }
        XCTAssertEqual(rows(plan), [[w[0], w[1]], [w[2], w[3]]], "four windows of minimum 500 × 300 do not fold into one row of 1470")
        XCTAssertFalse(plan.folded)
        // A preferred minimum larger than the tiles is a preference, not a reason for fewer columns.
        var roomy = options(4)
        roomy.preferredMinimum = CGSize(width: 600, height: 300)
        guard case .fits(let unknown) = Planner.initial(for: w, in: laptop, constraints: [:], options: roomy) else { return XCTFail() }
        XCTAssertEqual(rows(unknown), [w])
        // Gaps count: three windows of 480 fit 1470 side by side, not with 20-point gaps.
        var gapped = options(3)
        gapped.gap = 20
        let three = Array(w.prefix(3))
        let wide = Dictionary(uniqueKeysWithValues: three.map { ($0, SizeKnowledge.known(CGSize(width: 480, height: 300))) })
        XCTAssertEqual(Planner.gridColumns(for: three, in: laptop, constraints: wide, options: options(3)), 3)
        XCTAssertEqual(Planner.gridColumns(for: three, in: laptop, constraints: wide, options: gapped), 2)
    }

    func testWithNoCountThatFitsTheGridKeepsTheMaximumAndFolds() {
        let laptop = CGRect(x: 0, y: 33, width: 1470, height: 923)
        let w = ids(3)
        // Too tall for two rows and too wide for one: every count needs folding.
        let apps = Dictionary(uniqueKeysWithValues: w.map { ($0, SizeKnowledge.known(CGSize(width: 600, height: 600))) })
        XCTAssertEqual(Planner.gridColumns(for: w, in: laptop, constraints: apps, options: options(3)), 3)
        guard case .fits(let plan) = Planner.initial(for: w, in: laptop, constraints: apps, options: options(3)) else { return XCTFail() }
        XCTAssertTrue(plan.folded)
        XCTAssertEqual(plan.layout.gridRows?.rows, [w])
    }

    func testBuildingAgainKeepsSharesWhereRowsMatch() {
        let w = ids(9)
        var custom = Planner.gridLayout(Array(w.prefix(5)), columns: 3)
        custom = custom.replacingRoot(.split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.7, 0.3]),
            .split(.horizontal, children: [.leaf(w[2]), .leaf(w[3]), .leaf(w[4])], ratios: [0.5, 0.3, 0.2]),
        ], ratios: [0.4, 0.6]))
        // The same windows in the same rows: the layout itself, so a second arrangement changes nothing.
        XCTAssertEqual(Planner.gridLayout(Array(w.prefix(5)), columns: 3, keeping: custom), custom.marked(automaticShape: true))
        // A row holding the same windows keeps its shares wherever it is; the rows keep theirs while there are as many.
        let joined = Planner.gridLayout([w[8], w[0], w[1]], columns: 2, keeping: custom)
        XCTAssertEqual(joined.gridRows?.rows, [[w[8]], [w[0], w[1]]])
        XCTAssertEqual(joined.gridRows?.rowRatios, [[1], [0.7, 0.3]])
        XCTAssertEqual(joined.gridRows?.columnRatios, [0.4, 0.6])
        XCTAssertTrue(joined.automaticShape)
        // Other rows are even.
        let grown = Planner.gridLayout(Array(w.prefix(6)), columns: 3, keeping: custom)
        let third: Double = 1.0 / 3
        XCTAssertEqual(grown.gridRows?.rowRatios, [[third, third, third], [third, third, third]])
        XCTAssertEqual(grown.gridRows?.columnRatios, [0.4, 0.6])
    }

    func testAutomaticShapeIsSavedOnlyWhenSetAndStructuralEditsClearIt() throws {
        let w = ids(3)
        let grid = Planner.gridLayout(w, columns: 2)
        XCTAssertEqual(grid.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        XCTAssertTrue(grid.automaticShape)
        let data = try JSONEncoder().encode(grid)
        XCTAssertEqual(try JSONDecoder().decode(Layout.self, from: data), grid)
        let plain = try JSONEncoder().encode(grid.marked(automaticShape: false))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("automaticShape"))
        XCTAssertFalse(try JSONDecoder().decode(Layout.self, from: plain).automaticShape, "a layout saved before the mark is a custom one")
        // Keeping the structure keeps the mark.
        XCTAssertTrue(LayoutEdit.swap(w[0], w[2], in: grid).automaticShape)
        XCTAssertTrue(LayoutEdit.resize(w[1], axis: .horizontal, by: 0.1, in: grid)?.automaticShape == true)
        XCTAssertTrue(LayoutEdit.move(w[1], toward: w[2], direction: .right, in: grid).automaticShape)
        XCTAssertTrue(grid.removing([w[2]]).automaticShape)
        // Changing it clears the mark.
        XCTAssertFalse(LayoutEdit.join(w[2], with: w[0], direction: .up, in: grid).automaticShape)
        XCTAssertFalse(LayoutEdit.move(w[1], toward: w[0], direction: .up, in: grid).automaticShape)
        XCTAssertFalse(LayoutEdit.toggleOrientation(of: w[0], in: grid)?.automaticShape ?? true)
        XCTAssertFalse(LayoutEdit.toggleAccordion(of: w[0], in: grid)?.automaticShape ?? true)
    }

    /// A home from a custom layout is not taken back whole into the grid an explicit arrangement made since (and the other way round): the
    /// current layout stays the base, and the home only tells where the window returns.
    func testReturningKeepsTheCurrentStructureWhenTheMarkChanged() {
        let a = WindowID(1), b = WindowID(2)
        let custom = Layout(root: .split(.vertical, children: [.leaf(a), .leaf(b)], ratios: [0.3, 0.7]))
        let grid = Planner.gridLayout([a], columns: 2)
        let room = GridRoom(columns: 2) { _ in true }
        // The custom split does not come back: the window joins the grid as a new window does.
        let back = grid.returning(b, home: custom, room: room, grid: true)
        XCTAssertTrue(back.automaticShape)
        XCTAssertEqual(back.gridRows?.rows, [[a, b]])
        XCTAssertEqual(back.returning([b], home: custom, room: room, grid: true), back, "already back")
        XCTAssertTrue(grid.returning([b], home: custom, room: room, grid: true).automaticShape)
        // A custom layout made since does not take back a grid home whole either.
        let gridHome = Planner.gridLayout([a, b], columns: 1)
        let edited = Layout(root: .leaf(a))
        let keptCustom = edited.returning(b, home: gridHome, grid: true)
        XCTAssertFalse(keptCustom.automaticShape)
        XCTAssertEqual(Set(keptCustom.windowIDs), [a, b])
        // The same intent still takes the home back whole, ratios and all.
        XCTAssertEqual(Planner.gridLayout([a], columns: 2).returning(b, home: Planner.gridLayout([a, b], columns: 2), grid: true),
                       Planner.gridLayout([a, b], columns: 2))
        XCTAssertEqual(Layout(root: .leaf(a)).returning(b, home: custom, grid: true), custom)
        // Without the setting, the home comes back whole as before, whatever the mark.
        XCTAssertEqual(edited.returning(b, home: gridHome), gridHome)
    }

    func testAppendingGoesAfterTheLastWindowInTheOrder() {
        let w = ids(5)
        let grid = Planner.gridLayout(Array(w.prefix(4)), columns: 2)
        XCTAssertEqual(grid.appending(w[4]).windowIDs, w)
        XCTAssertTrue(grid.appending(w[4]).automaticShape)
        XCTAssertEqual(Layout(root: nil).appending(w[0]).windowIDs, [w[0]])
    }

    // MARK: Windows joining and leaving an automatic grid

    /// Room for every window: only the column count limits a row.
    func id(_ n: Int) -> WindowID { WindowID(UInt32(n)) }

    func room(_ columns: Int) -> GridRoom { GridRoom(columns: columns) { _ in true } }

    /// The grid of these rows with even shares.
    func grid(_ rows: [[Int]]) -> Layout {
        let ids = rows.map { $0.map { WindowID(UInt32($0)) } }
        let nodes: [LayoutNode] = ids.map { $0.count == 1 ? .leaf($0[0]) : .split(.horizontal, children: $0.map { .leaf($0) }, ratios: Array(repeating: 1 / Double($0.count), count: $0.count)) }
        let root: LayoutNode = nodes.count == 1 ? nodes[0] : .split(.vertical, children: nodes, ratios: Array(repeating: 1 / Double(nodes.count), count: nodes.count))
        return Layout(root: root, automaticShape: true)
    }

    func rows(_ layout: Layout) -> [[Int]]? { layout.gridRows?.rows.map { $0.map { Int($0.raw) } } }

    /// AB → C/AB → CD/AB → E/CD/AB with N 2: beside the focused window when its row has room, else a new row on top.
    func testANewWindowJoinsTheFocusedRowWhenItHasRoomElseANewTopRow() {
        var layout = grid([[1, 2]])
        layout = layout.gridAdding(id(3), beside: id(1), atEnd: false, room: room(2))
        XCTAssertEqual(rows(layout), [[3], [1, 2]])
        XCTAssertEqual(layout.gridRows?.columnRatios, [0.5, 0.5])
        layout = layout.gridAdding(id(4), beside: id(3), atEnd: false, room: room(2))
        XCTAssertEqual(rows(layout), [[3, 4], [1, 2]])
        layout = layout.gridAdding(id(5), beside: id(4), atEnd: false, room: room(2))
        XCTAssertEqual(rows(layout), [[5], [3, 4], [1, 2]])
        XCTAssertTrue(layout.automaticShape)
        // Beside the focused window, not at the end of its row.
        XCTAssertEqual(rows(grid([[1, 2], [3, 4, 5]]).gridAdding(id(6), beside: id(1), atEnd: false, room: room(3))), [[1, 6, 2], [3, 4, 5]])
    }

    /// The focused row is full: the row with the fewest windows that has room, the lower one on a tie; no focused window is the same.
    func testWithTheFocusedRowFullTheEmptiestRowWithRoomTakesIt() {
        XCTAssertEqual(rows(grid([[1, 2], [3], [4, 5, 6]]).gridAdding(id(7), beside: id(4), atEnd: false, room: room(3))), [[1, 2], [3, 7], [4, 5, 6]])
        XCTAssertEqual(rows(grid([[1, 2], [3, 4], [5, 6, 7]]).gridAdding(id(8), beside: id(5), atEnd: false, room: room(3))), [[1, 2], [3, 4, 8], [5, 6, 7]])
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAdding(id(4), beside: nil, atEnd: false, room: room(2))), [[1, 4], [2, 3]])
        XCTAssertEqual(rows(Layout(root: nil).gridAdding(id(1), beside: nil, atEnd: false, room: room(2))), [[1]])
    }

    /// Room is the room the windows actually have: a row that would no longer hold its windows side by side takes none.
    func testARowWithoutRoomForTheMinimumsTakesNoWindow() {
        let roomy = GridRoom(columns: 3) { ($0.gridRows?.rows.map(\.count).max() ?? 0) <= 2 }
        XCTAssertEqual(rows(grid([[1, 2]]).gridAdding(id(3), beside: id(1), atEnd: false, room: roomy)), [[3], [1, 2]])
        XCTAssertEqual(rows(grid([[1, 2]]).gridAdding(id(3), beside: id(1), atEnd: true, room: roomy)), [[1, 2], [3]])
    }

    /// `end`: the true end of the layout, a new row at the bottom when the bottom row is full.
    func testAtTheEndANewWindowEndsTheBottomRow() {
        var layout = grid([[1, 2]])
        layout = layout.gridAdding(id(3), beside: id(1), atEnd: true, room: room(2))
        XCTAssertEqual(rows(layout), [[1, 2], [3]])
        layout = layout.gridAdding(id(4), beside: id(1), atEnd: true, room: room(2))
        XCTAssertEqual(rows(layout), [[1, 2], [3, 4]])
        XCTAssertEqual(layout.windowIDs.last, id(4))
    }

    /// A window leaves its row and the others keep their shares; nothing slides between rows.
    func testAWindowLeavesOnlyItsRow() {
        let layout = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(id(1)), .leaf(id(2)), .leaf(id(3))], ratios: [0.5, 0.25, 0.25]),
            .split(.horizontal, children: [.leaf(id(4)), .leaf(id(5))], ratios: [0.6, 0.4]),
        ], ratios: [0.4, 0.6]), automaticShape: true)
        let pruned = layout.gridRemoving([id(2)], room: room(3))
        XCTAssertEqual(rows(pruned), [[1, 3], [4, 5]])
        XCTAssertEqual(pruned.gridRows?.rowRatios[0][0] ?? 0, 2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(pruned.gridRows?.rowRatios[1], [0.6, 0.4])
        XCTAssertEqual(pruned.gridRows?.columnRatios, [0.4, 0.6])
        // AB/CD less D is AB/C: no row holds a single window to move.
        XCTAssertEqual(rows(grid([[1, 2], [3, 4]]).gridRemoving([id(4)], room: room(2))), [[1, 2], [3]])
        // An emptied row goes.
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridRemoving([id(1)], room: room(2))), [[2, 3]])
    }

    /// One window leaving a row of two or more: a window alone in another row takes its slot and share (E/AB/CD less C is AB/ED).
    func testASingleWindowMovesIntoTheSlotLeft() {
        let e = 5
        let layout = Layout(root: .split(.vertical, children: [
            .leaf(id(e)),
            .split(.horizontal, children: [.leaf(id(1)), .leaf(id(2))], ratios: [0.5, 0.5]),
            .split(.horizontal, children: [.leaf(id(3)), .leaf(id(4))], ratios: [0.6, 0.4]),
        ], ratios: [0.2, 0.4, 0.4]), automaticShape: true)
        let moved = layout.gridRemoving([id(3)], room: room(2))
        XCTAssertEqual(rows(moved), [[1, 2], [e, 4]], "D stays on the right")
        XCTAssertEqual(moved.gridRows?.rowRatios[1], [0.6, 0.4])
        XCTAssertEqual(moved.gridRows?.columnRatios, [0.5, 0.5])
        XCTAssertTrue(moved.automaticShape)
        // Three columns and the singleton row below: A/BCD/EFG less F is BCD/EAG; AB/CD/E less A is EB/CD.
        XCTAssertEqual(rows(grid([[1], [2, 3, 4], [5, 6, 7]]).gridRemoving([id(6)], room: room(3))), [[2, 3, 4], [5, 1, 7]])
        XCTAssertEqual(rows(grid([[1, 2], [3, 4], [5]]).gridRemoving([id(1)], room: room(2))), [[5, 2], [3, 4]])
        // A/BC less B: the two left share one row.
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridRemoving([id(2)], room: room(2))), [[1, 3]])
        // Several single rows: the topmost moves.
        XCTAssertEqual(rows(grid([[1], [2], [3, 4]]).gridRemoving([id(3)], room: room(2))), [[2], [1, 4]])
    }

    /// The exception applies only when it fits without folding, only to one window leaving, and only with `room`.
    func testWindowsLeavingTogetherOrWithoutRoomAreOnlyRemoved() {
        let layout = grid([[5], [1, 2], [3, 4]])
        XCTAssertEqual(rows(layout.gridRemoving([id(3)], room: GridRoom(columns: 2) { _ in false })), [[5], [1, 2], [4]])
        XCTAssertEqual(rows(layout.gridRemoving([id(3), id(1)], room: room(2))), [[5], [2], [4]])
        XCTAssertEqual(rows(layout.gridRemoving([id(3)], room: nil)), [[5], [1, 2], [4]])
        XCTAssertEqual(rows(layout.gridRemoving([id(5)], room: room(2))), [[1, 2], [3, 4]], "a single window leaving its own row")
    }

    /// A window returning within the departure memory takes its home back whole after the single window moved into its slot, and the plain
    /// removal is recognized too.
    func testAReturningWindowUndoesTheMove() {
        let home = Layout(root: .split(.vertical, children: [
            .leaf(id(5)),
            .split(.horizontal, children: [.leaf(id(1)), .leaf(id(2))], ratios: [0.5, 0.5]),
            .split(.horizontal, children: [.leaf(id(3)), .leaf(id(4))], ratios: [0.6, 0.4]),
        ], ratios: [0.2, 0.4, 0.4]), automaticShape: true)
        let moved = home.gridRemoving([id(3)], room: room(2))
        XCTAssertEqual(moved.returning(id(3), home: home, room: room(2), grid: true), home)
        XCTAssertEqual(moved.returning([id(3)], home: home, room: room(2), grid: true), home)
        let plain = grid([[1, 2], [3, 4]])
        XCTAssertEqual(plain.gridRemoving([id(4)], room: room(2)).returning(id(4), home: plain, room: room(2), grid: true), plain)
    }

    /// When the layout changed meanwhile, a returning window goes beside its old neighbor if that row has room, into a row of its own where it
    /// was alone, and otherwise where a new window goes: a full row does not take it.
    func testAReturningWindowGoesWhereThereIsRoomWhenTheLayoutChanged() {
        let home = grid([[5], [1, 2], [3, 4]])
        // C left (E moved into its slot) and F joined on top; D's row is full, so C joins F's row.
        let current = home.gridRemoving([id(3)], room: room(2)).gridAdding(id(6), beside: nil, atEnd: false, room: room(2))
        XCTAssertEqual(rows(current), [[6], [1, 2], [5, 4]])
        XCTAssertEqual(rows(current.returning(id(3), home: home, room: room(2), grid: true)), [[6, 3], [1, 2], [5, 4]])
        // D left, then B's share changed: D goes back beside C.
        let edited = Layout(root: .split(.vertical, children: [
            .leaf(id(5)), .split(.horizontal, children: [.leaf(id(1)), .leaf(id(2))], ratios: [0.8, 0.2]), .leaf(id(3)),
        ], ratios: [0.2, 0.4, 0.4]), automaticShape: true)
        XCTAssertEqual(rows(edited.returning(id(4), home: home, room: room(2), grid: true)), [[5], [1, 2], [3, 4]])
        XCTAssertEqual(edited.returning(id(4), home: home, room: room(2), grid: true).gridRows?.rowRatios[1], [0.8, 0.2], "the edit stays")
        // E was alone above AB: a row of its own above AB again.
        let shrunk = grid([[1, 2], [3, 4], [6]])
        XCTAssertEqual(rows(shrunk.returning(id(5), home: home, room: room(2), grid: true)), [[5], [1, 2], [3, 4], [6]])
        // Two windows of one home come back together.
        XCTAssertEqual(grid([[5], [1, 2]]).returning([id(3), id(4)], home: home, room: room(2), grid: true), home)
    }

    /// `GridJoin` places only the windows the arrangement tiles: returning windows of one home first, those still away (not back yet, or not
    /// tiled now) left out of the home; then new windows, each beside the one before it, skipping any not tiled.
    func testAJoinPlacesOnlyTheWindowsTiledAndCountsTheOthersAway() {
        let home = grid([[5], [1, 2], [3, 4]])
        let left = grid([[5], [1, 2]])
        // C and D left together; both come back now, but D is not tiled: C takes its own row back, without D.
        let back = GridJoin(returns: [.init(home: home, ids: [id(3), id(4)])], anchor: nil, atEnd: false)
        XCTAssertEqual(rows(back.place(into: left, eligible: [id(5), id(1), id(2), id(3)], room: room(2))), [[5], [1, 2], [3]])
        // Only C comes back; D is still away.
        let one = GridJoin(returns: [.init(home: home, ids: [id(3)], away: [id(4)])], anchor: nil, atEnd: false)
        let c = one.place(into: left, eligible: [id(5), id(1), id(2), id(3)], room: room(2))
        XCTAssertEqual(rows(c), [[5], [1, 2], [3]])
        XCTAssertEqual(GridJoin(returns: [.init(home: home, ids: [id(4)])], anchor: nil, atEnd: false)
            .place(into: c, eligible: [id(5), id(1), id(2), id(3), id(4)], room: room(2)), home)
        // X and Y beside A, X not tiled: Y beside A.
        let new = GridJoin(added: [id(6), id(7)], anchor: id(5), atEnd: false)
        XCTAssertEqual(rows(new.place(into: left, eligible: [id(5), id(1), id(2), id(7)], room: room(2))), [[5, 7], [1, 2]])
    }

    /// A home taken back whole keeps the shares of rows that did not change meanwhile, a small edit included: AB set to 51:49 after C left
    /// E/AB/CD (AB/ED) stays 51:49 when C comes back; a share that only differs by rounding comes back as it is too.
    func testAHomeTakenBackKeepsTheSharesOfRowsThatDidNotChange() {
        let home = grid([[5], [1, 2], [3, 4]])
        let moved = home.gridRemoving([id(3)], room: room(2))
        XCTAssertEqual(rows(moved), [[1, 2], [5, 4]])
        for share in [0.51, 0.5004] {
            let edited = Layout(root: .split(.vertical, children: [
                .split(.horizontal, children: [.leaf(id(1)), .leaf(id(2))], ratios: [share, 1 - share]),
                .split(.horizontal, children: [.leaf(id(5)), .leaf(id(4))], ratios: [0.5, 0.5]),
            ], ratios: [0.5, 0.5]), automaticShape: true)
            let back = edited.returning(id(3), home: home, room: room(2), grid: true)
            XCTAssertEqual(rows(back), [[5], [1, 2], [3, 4]], "\(share)")
            XCTAssertEqual(back.gridRows?.rowRatios[1] ?? [], [share, 1 - share], "\(share)")
        }
        // Nothing changed: the home itself.
        XCTAssertEqual(moved.returning(id(3), home: home, room: room(2), grid: true), home)
        // A row the window comes back to keeps the shares its other windows have among themselves: ABC less B with A:C set to 51:49.
        let three = grid([[1, 2, 3]])
        let ac = Layout(root: .split(.horizontal, children: [.leaf(id(1)), .leaf(id(3))], ratios: [0.51, 0.49]), automaticShape: true)
        let abc = ac.returning(id(2), home: three, room: room(3), grid: true)
        XCTAssertEqual(rows(abc), [[1, 2, 3]])
        let shares = abc.gridRows?.rowRatios[0] ?? []
        XCTAssertEqual(shares[1], 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(shares[0] / shares[2], 0.51 / 0.49, accuracy: 1e-9)
        XCTAssertEqual(three.removing([id(2)]).returning(id(2), home: three, room: room(3), grid: true), three)
    }
}
