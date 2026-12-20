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

    /// The grid with these rows and shares, and these row heights.
    func grid(_ rows: [[Int]], shares: [[Double]], heights: [Double]) -> Layout {
        let nodes: [LayoutNode] = zip(rows, shares).map { row, ratios in
            row.count == 1 ? .leaf(id(row[0])) : .split(.horizontal, children: row.map { .leaf(id($0)) }, ratios: ratios)
        }
        return Layout(root: nodes.count == 1 ? nodes[0] : .split(.vertical, children: nodes, ratios: heights), automaticShape: true)
    }

    /// New windows go to the end of the order, whatever has focus, and the grid is wrapped again as the explicit arrangement builds it:
    /// AB → A/BC → AB/CD → A/BC/DE with N 2, and A/CD with E is AC/DE.
    func testNewWindowsGoToTheEndAndTheGridIsWrappedAgain() {
        var layout = grid([[1, 2]])
        layout = layout.gridAppending([id(3)], room: room(2))
        XCTAssertEqual(rows(layout), [[1], [2, 3]])
        layout = layout.gridAppending([id(4)], room: room(2))
        XCTAssertEqual(rows(layout), [[1, 2], [3, 4]])
        layout = layout.gridAppending([id(5)], room: room(2))
        XCTAssertEqual(rows(layout), [[1], [2, 3], [4, 5]])
        XCTAssertTrue(layout.automaticShape)
        XCTAssertEqual(layout, Planner.gridLayout(ids(5), columns: 2), "the grid Arrange Now builds")
        XCTAssertEqual(rows(grid([[1], [3, 4]]).gridAppending([id(5)], room: room(2))), [[1, 3], [4, 5]])
        // N 3: five windows are AB/CDE.
        XCTAssertEqual(rows(grid([[1], [2, 3, 4]]).gridAppending([id(5)], room: room(3))), [[1, 2], [3, 4, 5]])
        // A batch joins at once, in its order; windows already in the grid are not added again.
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4), id(2), id(5)], room: room(2))), [[1], [2, 3], [4, 5]])
        XCTAssertEqual(rows(Layout(root: nil, automaticShape: true).gridAppending([id(1), id(2), id(3)], room: room(2))), [[1], [2, 3]])
    }

    /// The count is the most, from N down, whose grid has room; when none has, the widest row the grid has now.
    func testAWrappedGridTakesTheMostColumnsThatHaveRoom() {
        let two = GridRoom(columns: 3) { ($0.gridRows?.rows.map(\.count).max() ?? 0) <= 2 }
        XCTAssertEqual(rows(grid([[1, 2]]).gridAppending([id(3)], room: two)), [[1], [2, 3]])
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4)], room: room(3))), [[1], [2, 3, 4]])
        let none = GridRoom(columns: 3) { _ in false }
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4)], room: none)), [[1, 2], [3, 4]])
    }

    /// The last window in the order leaving wraps the rest again: AB/CD less D is A/BC, A/BC less C is AB, A/BC/DE less E is AB/CD; a window
    /// that joins and leaves again leaves the grid as it was.
    func testTheLastWindowLeavingWrapsTheRestAgain() {
        XCTAssertEqual(rows(grid([[1, 2], [3, 4]]).gridRemoving([id(4)], room: room(2))), [[1], [2, 3]])
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridRemoving([id(3)], room: room(2))), [[1, 2]])
        XCTAssertEqual(rows(grid([[1], [2, 3], [4, 5]]).gridRemoving([id(5)], room: room(2))), [[1, 2], [3, 4]])
        XCTAssertEqual(rows(grid([[1, 2], [3, 4, 5]]).gridRemoving([id(5)], room: room(3))), [[1], [2, 3, 4]])
        let edited = grid([[1, 2], [3, 4]], shares: [[0.6, 0.4], [0.7, 0.3]], heights: [0.3, 0.7])
        for start in [grid([[1, 2]]), grid([[1], [2, 3]]), grid([[1, 2], [3, 4]]), edited, grid([[1, 2, 3]], shares: [[0.5, 0.3, 0.2]], heights: [1])] {
            let columns = start.gridRows!.rows.map(\.count).max()!
            let back = start.gridAppending([id(9)], room: room(columns)).gridRemoving([id(9)], room: room(columns))
            XCTAssertEqual(back.gridRows?.rows, start.gridRows?.rows)
            XCTAssertEqual(back.gridRows?.rowRatios, start.gridRows?.rowRatios, "\(rows(start)!)")
        }
        // The heights stay only while the number of rows does: AB/CD with E has three rows.
        XCTAssertEqual(grid([[1], [2, 3]], shares: [[1], [0.5, 0.5]], heights: [0.3, 0.7]).gridAppending([id(4)], room: room(2))
            .gridRemoving([id(4)], room: room(2)).gridRows?.columnRatios, [0.3, 0.7])
        XCTAssertEqual(edited.gridAppending([id(9)], room: room(2)).gridRemoving([id(9)], room: room(2)).gridRows?.columnRatios, [0.5, 0.5])
        // Another window leaving keeps the rows; windows leaving together are only removed.
        XCTAssertEqual(rows(grid([[1, 2], [3, 4]]).gridRemoving([id(2)], room: room(2))), [[1], [3, 4]])
        XCTAssertEqual(rows(grid([[1], [2, 3], [4, 5]]).gridRemoving([id(4), id(5)], room: room(2))), [[1], [2, 3]])
        // Without room, only removed.
        XCTAssertEqual(rows(grid([[1, 2], [3, 4]]).gridRemoving([id(4)], room: nil)), [[1, 2], [3]])
    }

    /// Wrapping keeps widths set by hand where rows match from the bottom with as many windows, and the heights while there are as many rows.
    func testWrappingKeepsSharesRowByRowFromTheBottom() {
        let edited = grid([[1, 2], [3, 4]], shares: [[0.6, 0.4], [0.7, 0.3]], heights: [0.3, 0.7])
        // AB/CD and E: BC takes AB's widths and DE CD's; three rows share the height evenly.
        let added = edited.gridAppending([id(5)], room: room(2))
        XCTAssertEqual(rows(added), [[1], [2, 3], [4, 5]])
        XCTAssertEqual(added.gridRows?.rowRatios[1], [0.6, 0.4])
        XCTAssertEqual(added.gridRows?.rowRatios[2], [0.7, 0.3])
        for share in added.gridRows?.columnRatios ?? [] { XCTAssertEqual(share, 1.0 / 3, accuracy: 1e-9) }
        // AB/CD less D: BC takes CD's widths, and the heights stay with two rows.
        let removed = edited.gridRemoving([id(4)], room: room(2))
        XCTAssertEqual(rows(removed), [[1], [2, 3]])
        XCTAssertEqual(removed.gridRows?.rowRatios[1], [0.7, 0.3])
        XCTAssertEqual(removed.gridRows?.columnRatios, [0.3, 0.7])
        // One row: the windows that stay keep their shares among themselves; a window added after them takes the average share.
        let three = grid([[1, 2, 3]], shares: [[0.5, 0.3, 0.2]], heights: [1])
        let two = three.gridRemoving([id(3)], room: room(3)).gridRows?.rowRatios[0] ?? []
        XCTAssertEqual(two[0] / two[1], 0.5 / 0.3, accuracy: 1e-9)
        let four = grid([[1, 2]], shares: [[0.6, 0.4]], heights: [1]).gridAppending([id(3)], room: room(3)).gridRows?.rowRatios[0] ?? []
        XCTAssertEqual(four[0] / four[1], 0.6 / 0.4, accuracy: 1e-9)
        XCTAssertEqual(four[2], 1.0 / 3, accuracy: 1e-9)
        // Without room for the kept widths, the rows divide evenly; the heights stay while they have room.
        let evenWidths = GridRoom(columns: 2) { layout in layout.gridRows?.rowRatios.allSatisfy { Set($0).count == 1 } ?? false }
        let fallback = edited.gridRemoving([id(4)], room: evenWidths)
        XCTAssertEqual(fallback.gridRows?.rowRatios[1], [0.5, 0.5])
        XCTAssertEqual(fallback.gridRows?.columnRatios, [0.3, 0.7])
        let evenly = GridRoom(columns: 2) { layout in (layout.gridRows.map { [$0.columnRatios] + $0.rowRatios } ?? []).allSatisfy { Set($0).count == 1 } }
        XCTAssertEqual(edited.gridRemoving([id(4)], room: evenly).gridRows?.columnRatios, [0.5, 0.5])
    }

    /// A layout LazySpace did not build is never wrapped: a new window joins beside the focused window when its row has room, else the
    /// emptiest row with room (the lower on a tie), else a new row on top; with `end`, the end of the bottom row, else a new row at the bottom.
    func testACustomLayoutTakesNewWindowsAsBefore() {
        let custom = grid([[1, 2], [3, 4]]).marked(automaticShape: false)
        XCTAssertEqual(rows(custom.gridAppending([id(5)], room: room(2))), [[5], [1, 2], [3, 4]])
        XCTAssertEqual(custom.gridAppending([id(5)], room: room(2)).automaticShape, false)
        XCTAssertEqual(rows(custom.gridAdding(id(5), beside: id(1), atEnd: false, room: room(3))), [[1, 5, 2], [3, 4]])
        XCTAssertEqual(rows(grid([[1, 2], [3]]).marked(automaticShape: false).gridAdding(id(5), beside: id(1), atEnd: false, room: room(2))), [[1, 2], [3, 5]])
        XCTAssertEqual(rows(custom.gridAdding(id(5), beside: id(1), atEnd: true, room: room(2))), [[1, 2], [3, 4], [5]])
        // A custom home taken back into an emptied layout keeps the placement setting for the new window: with N 1 and `end`, A/B with C is
        // A/B/C, not A/BC.
        let stacked = Layout(root: .split(.vertical, children: [.leaf(id(1)), .leaf(id(2))], ratios: [0.5, 0.5]))
        let join = GridJoin(returns: [.init(home: stacked, ids: [id(1), id(2)])], added: [id(3)], anchor: nil, atEnd: true)
        let placed = join.place(into: Layout(root: nil, automaticShape: true), eligible: ids(3), room: room(1))
        XCTAssertEqual(rows(placed), [[1], [2], [3]])
        XCTAssertFalse(placed.automaticShape)
        let beside = GridJoin(returns: [.init(home: stacked, ids: [id(1), id(2)])], added: [id(3)], anchor: id(1), atEnd: false)
        XCTAssertEqual(rows(beside.place(into: Layout(root: nil, automaticShape: true), eligible: ids(3), room: room(1))), [[3], [1], [2]])
    }

    /// When no count has room for the wrapped grid, the rows stay and new windows take new rows at the bottom, in their order: A/BC with D, too
    /// wide to share a row where four rows are too tall, is A/BC/D. Not with a row of more than N (N lowered): then the grid is wrapped at
    /// N, never wider, the same as when a wrap has room.
    func testWhenNoWrapHasRoomTheRowsStayAndNewWindowsTakeRowsAtTheBottom() {
        func alone(_ wide: Int, rows most: Int) -> GridRoom {
            GridRoom(columns: 2) { layout in
                guard let rows = layout.gridRows?.rows else { return false }
                let wide = WindowID(UInt32(wide))
                return rows.count <= most && rows.allSatisfy { !$0.contains(wide) || $0.count == 1 }
            }
        }
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4)], room: alone(4, rows: 3))), [[1], [2, 3], [4]])
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4), id(5)], room: alone(4, rows: 4))), [[1], [2, 3], [4], [5]])
        // A wrap that has room still wins.
        XCTAssertEqual(rows(grid([[1], [2, 3]]).gridAppending([id(4)], room: alone(4, rows: 4))), [[1], [2], [3], [4]])
        let none = GridRoom(columns: 2) { _ in false }
        XCTAssertEqual(rows(grid([[1, 2, 3]]).gridAppending([id(4)], room: none)), [[1, 2], [3, 4]])
        XCTAssertEqual(rows(grid([[1, 2, 3]]).gridAppending([id(4)], room: room(2))), [[1, 2], [3, 4]])
    }

    /// When no count has room for the rest, the last window leaving is only removed if the rows then have room: A/BC/DE less E with A too
    /// wide to share a row is A/BC/D, and AB/CD less D where B and C cannot share a row and three rows are too tall is AB/C (D back is AB/CD).
    func testWhenNoWrapHasRoomTheLastWindowIsOnlyRemoved() {
        let aloneA = GridRoom(columns: 2) { layout in
            guard let rows = layout.gridRows?.rows else { return false }
            return rows.count <= 3 && rows.allSatisfy { !$0.contains(WindowID(1)) || $0.count == 1 }
        }
        XCTAssertEqual(rows(grid([[1], [2, 3], [4, 5]]).gridRemoving([id(5)], room: aloneA)), [[1], [2, 3], [4]])
        // Lowering the maximum to two and losing the last window together leaves no row over the new limit.
        XCTAssertEqual(rows(grid([[1], [2], [3, 4, 5]]).gridRemoving([id(5)], room: aloneA)), [[1], [2], [3, 4]])
        let apart = GridRoom(columns: 2) { layout in
            guard let rows = layout.gridRows?.rows else { return false }
            return rows.count <= 2 && rows.allSatisfy { !($0.contains(WindowID(2)) && $0.contains(WindowID(3))) }
        }
        let abcd = grid([[1, 2], [3, 4]])
        let left = abcd.gridRemoving([id(4)], room: apart)
        XCTAssertEqual(rows(left), [[1, 2], [3]])
        XCTAssertEqual(left.returning(id(4), home: abcd, room: apart, grid: true), abcd)
        // N lowered below the widest row: the rest is wrapped at N whether or not a count has room, never wider.
        let wide = grid([[1, 2, 3], [4, 5, 6]])
        XCTAssertEqual(rows(wide.gridRemoving([id(6)], room: room(2))), [[1], [2, 3], [4, 5]])
        XCTAssertEqual(rows(wide.gridRemoving([id(6)], room: GridRoom(columns: 2) { _ in false })), [[1], [2, 3], [4, 5]])
    }

    /// A window coming back after the last-window wrap is recognized by the rows alone, so edits made meanwhile do not keep it from its home,
    /// and they pass on where they can: AB/C/EF less F is AB/CE; with CE set to 70:30 and the rows to 65:35, F back is AB/C/EF with EF at
    /// 70:30 (three rows, so the heights are the home's). AB/CDE less E is A/BCD; with the rows set to 30:70, E back keeps 30:70.
    func testAReturningWindowKeepsEditsMadeToTheWrappedGrid() {
        let home = grid([[1, 2], [3], [5, 6]])
        let wrapped = home.gridRemoving([id(6)], room: room(2))
        XCTAssertEqual(rows(wrapped), [[1, 2], [3, 5]])
        let edited = grid([[1, 2], [3, 5]], shares: [[0.5, 0.5], [0.7, 0.3]], heights: [0.65, 0.35])
        let back = edited.returning(id(6), home: home, room: room(2), grid: true)
        XCTAssertEqual(rows(back), [[1, 2], [3], [5, 6]])
        XCTAssertEqual(back.gridRows?.rowRatios[2], [0.7, 0.3])
        XCTAssertEqual(back.gridRows?.columnRatios, home.gridRows?.columnRatios)
        let five = grid([[1, 2], [3, 4, 5]])
        XCTAssertEqual(rows(five.gridRemoving([id(5)], room: room(3))), [[1], [2, 3, 4]])
        let taller = grid([[1], [2, 3, 4]], shares: [[1], [1.0 / 3, 1.0 / 3, 1.0 / 3]], heights: [0.3, 0.7])
        let up = taller.returning([id(5)], home: five, room: room(3), grid: true)
        XCTAssertEqual(rows(up), [[1, 2], [3, 4, 5]])
        XCTAssertEqual(up.gridRows?.columnRatios, [0.3, 0.7])
        // Nothing edited: the home itself.
        XCTAssertEqual(wrapped.returning(id(6), home: home, room: room(2), grid: true), home)
    }

    func testTailReturnKeepsOriginalWidthsAndRecognizesRowsAfterRaisingTheLimit() {
        let home = grid([[1, 2], [3], [5, 6]], shares: [[0.8, 0.2], [1], [0.5, 0.5]], heights: [0.3, 0.3, 0.4])
        let left = home.gridRemoving([id(6)], room: room(2))
        XCTAssertEqual(left.gridRows?.rowRatios.first, [0.5, 0.5])
        XCTAssertEqual(left.returning(id(6), home: home, room: room(2), grid: true), home)
        let four = grid([[1, 2], [3, 4]])
        let three = four.gridRemoving([id(4)], room: room(2))
        XCTAssertEqual(three.returning(id(4), home: four, room: room(3), grid: true), four)
    }

    /// `GridJoin.placing` says whether windows joined at the end: new ones, or a returning window that has neither its home nor a neighbor's
    /// row; not one that took its home back.
    func testAPlacementSaysWhetherWindowsJoinedAtTheEnd() {
        XCTAssertTrue(GridJoin(added: [id(4)]).placing(into: grid([[1], [2, 3]]), eligible: ids(4), room: room(2)).wrapped)
        let abcd = grid([[1, 2], [3, 4]])
        let home = GridJoin(returns: [.init(home: abcd, ids: [id(4)])]).placing(into: abcd.gridRemoving([id(4)], room: room(2)), eligible: ids(4), room: room(2))
        XCTAssertEqual(home.layout, abcd)
        XCTAssertFalse(home.wrapped)
        let ax = grid([[9, 2]])
        let end = GridJoin(returns: [.init(home: ax, ids: [id(2)])]).placing(into: grid([[1]]), eligible: [id(1), id(2)], room: room(2))
        XCTAssertEqual(rows(end.layout), [[1, 2]])
        XCTAssertTrue(end.wrapped)
        XCTAssertFalse(GridJoin().placing(into: abcd, eligible: ids(4), room: room(2)).wrapped)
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
        // AB/CD less B is A/CD: no row holds a single window to move.
        XCTAssertEqual(rows(grid([[1, 2], [3, 4]]).gridRemoving([id(2)], room: room(2))), [[1], [3, 4]])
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
        XCTAssertEqual(plain.gridRemoving([id(2)], room: room(2)).returning(id(2), home: plain, room: room(2), grid: true), plain)
    }

    /// After the last window left and the rest were wrapped again, the window coming back takes its home back whole: AB/CD after D returns to
    /// A/BC, A/BC/DE after E returns to AB/CD, and AB/CD after C and then D left (A/BC, then AB) and come back together, latest first.
    func testAReturningWindowUndoesTheWrapAfterTheLastWindowLeft() {
        let edited = grid([[1, 2], [3, 4]], shares: [[0.6, 0.4], [0.7, 0.3]], heights: [0.3, 0.7])
        for home in [grid([[1, 2], [3, 4]]), edited, grid([[1], [2, 3], [4, 5]])] {
            let last = home.windowIDs.last!
            let left = home.gridRemoving([last], room: room(2))
            XCTAssertNotEqual(rows(left), rows(home.removing([last])))
            XCTAssertEqual(left.returning(last, home: home, room: room(2), grid: true), home)
            XCTAssertEqual(left.returning([last], home: home, room: room(2), grid: true), home)
        }
        let abcd = grid([[1, 2], [3, 4]])
        let abc = abcd.gridRemoving([id(4)], room: room(2))
        let ab = abc.gridRemoving([id(3)], room: room(2))
        XCTAssertEqual(rows(ab), [[1, 2]])
        let back = GridJoin(returns: [.init(home: abc, ids: [id(3)]), .init(home: abcd, ids: [id(4)])])
        XCTAssertEqual(back.place(into: ab, eligible: ids(4), room: room(2)), abcd)
        // Coming back after another window joined, it goes to the end as a new window does.
        let joined = abc.gridAppending([id(5)], room: room(2))
        XCTAssertEqual(rows(joined), [[1, 2], [3, 5]])
        XCTAssertEqual(rows(joined.returning(id(4), home: abcd, room: room(2), grid: true)), [[1], [2, 3], [5, 4]])
    }

    /// When the layout changed meanwhile, a returning window goes beside its old neighbor if that row has room, into a row of its own where it
    /// was alone, and otherwise where a new window goes: a full row does not take it.
    func testAReturningWindowGoesWhereThereIsRoomWhenTheLayoutChanged() {
        let home = grid([[5], [1, 2], [3, 4]])
        // C left (E moved into its slot) and F joined at the end; D's row is full, so C goes to the end as a new window does.
        let current = home.gridRemoving([id(3)], room: room(2)).gridAppending([id(6)], room: room(2))
        XCTAssertEqual(rows(current), [[1], [2, 5], [4, 6]])
        XCTAssertEqual(rows(current.returning(id(3), home: home, room: room(2), grid: true)), [[1, 2], [5, 4], [6, 3]])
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

    func testReturnReportsHowTheWindowWasPlacedEvenWhenBothChoicesLookAlike() {
        let current = grid([[8], [2]])
        let neighbor = GridJoin(returns: [.init(home: grid([[1, 2, 3]]), ids: [id(3)])])
        let missing = GridJoin(returns: [.init(home: grid([[1, 3]]), ids: [id(3)])])
        let eligible = [id(8), id(2), id(3)]
        let beside = neighbor.placing(into: current, eligible: eligible, room: room(2))
        let appended = missing.placing(into: current, eligible: eligible, room: room(2))
        XCTAssertEqual(rows(beside.layout), [[8], [2, 3]])
        XCTAssertEqual(beside.layout, appended.layout)
        XCTAssertFalse(beside.wrapped)
        XCTAssertTrue(appended.wrapped)
    }

    /// `GridJoin` places only the windows the arrangement tiles: returning windows of one home first, those still away (not back yet, or not
    /// tiled now) left out of the home; then new windows together at the end, skipping any not tiled.
    func testAJoinPlacesOnlyTheWindowsTiledAndCountsTheOthersAway() {
        let home = grid([[5], [1, 2], [3, 4]])
        let left = grid([[5], [1, 2]])
        // C and D left together; both come back now, but D is not tiled: C takes its own row back, without D.
        let back = GridJoin(returns: [.init(home: home, ids: [id(3), id(4)])])
        XCTAssertEqual(rows(back.place(into: left, eligible: [id(5), id(1), id(2), id(3)], room: room(2))), [[5], [1, 2], [3]])
        // Only C comes back; D is still away.
        let one = GridJoin(returns: [.init(home: home, ids: [id(3)], away: [id(4)])])
        let c = one.place(into: left, eligible: [id(5), id(1), id(2), id(3)], room: room(2))
        XCTAssertEqual(rows(c), [[5], [1, 2], [3]])
        XCTAssertEqual(GridJoin(returns: [.init(home: home, ids: [id(4)])])
            .place(into: c, eligible: [id(5), id(1), id(2), id(3), id(4)], room: room(2)), home)
        // X and Y join, X not tiled: Y at the end, the grid wrapped again.
        let new = GridJoin(added: [id(6), id(7)])
        XCTAssertEqual(rows(new.place(into: left, eligible: [id(5), id(1), id(2), id(7)], room: room(2))), [[5, 1], [2, 7]])
        // Returning windows come before new ones: C takes its row back, then X joins at the end.
        let both = GridJoin(returns: [.init(home: home, ids: [id(3)], away: [id(4)])], added: [id(6)])
        XCTAssertEqual(rows(both.place(into: left, eligible: [id(5), id(1), id(2), id(3), id(6)], room: room(2))), [[5], [1, 2], [3, 6]])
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
