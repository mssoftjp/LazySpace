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
        for (columns, count, expected) in [(4, 4, [[1, 2, 3, 4]]), (4, 5, [[1, 2, 3, 4], [5]]), (4, 9, [[1, 2, 3, 4], [5, 6, 7, 8], [9]]),
                                           (1, 5, [[1], [2], [3], [4], [5]]), (3, 2, [[1, 2]])] {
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

    func testWrappingAgainKeepsSharesWhereRowsMatch() {
        let w = ids(6)
        var custom = Planner.gridLayout(Array(w.prefix(5)), columns: 3)
        custom = custom.replacingRoot(.split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.3, 0.2]),
            .split(.horizontal, children: [.leaf(w[3]), .leaf(w[4])], ratios: [0.7, 0.3]),
        ], ratios: [0.6, 0.4]))
        // The same windows in the same rows: the layout itself, so a second arrangement changes nothing.
        XCTAssertEqual(Planner.gridLayout(Array(w.prefix(5)), columns: 3, keeping: custom), custom.marked(automaticShape: true))
        // A sixth window: the first row and the column keep their shares; the second row now holds three and is even.
        let grown = Planner.gridLayout(w, columns: 3, keeping: custom)
        XCTAssertEqual(grown.gridRows?.rowRatios, [[0.5, 0.3, 0.2], [1.0 / 3, 1.0 / 3, 1.0 / 3]])
        XCTAssertEqual(grown.gridRows?.columnRatios, [0.6, 0.4])
        XCTAssertTrue(grown.automaticShape)
        // Four windows wrap into two rows of two: the first row now holds two of three and is even; the second still holds two and keeps its shares.
        let shrunk = Planner.gridLayout(Array(w.prefix(4)), columns: 2, keeping: custom)
        XCTAssertEqual(shrunk.gridRows?.rowRatios, [[0.5, 0.5], [0.7, 0.3]])
        XCTAssertEqual(shrunk.gridRows?.columnRatios, [0.6, 0.4])
    }

    func testAutomaticShapeIsSavedOnlyWhenSetAndStructuralEditsClearIt() throws {
        let w = ids(3)
        let grid = Planner.gridLayout(w, columns: 2)
        XCTAssertTrue(grid.automaticShape)
        let data = try JSONEncoder().encode(grid)
        XCTAssertEqual(try JSONDecoder().decode(Layout.self, from: data), grid)
        let plain = try JSONEncoder().encode(grid.marked(automaticShape: false))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("automaticShape"))
        XCTAssertFalse(try JSONDecoder().decode(Layout.self, from: plain).automaticShape, "a layout saved before the mark is a custom one")
        // Keeping the structure keeps the mark.
        XCTAssertTrue(LayoutEdit.swap(w[0], w[2], in: grid).automaticShape)
        XCTAssertTrue(LayoutEdit.resize(w[0], axis: .horizontal, by: 0.1, in: grid)?.automaticShape == true)
        XCTAssertTrue(LayoutEdit.move(w[0], toward: w[1], direction: .right, in: grid).automaticShape)
        XCTAssertTrue(grid.removing([w[2]]).automaticShape)
        // Changing it clears the mark.
        XCTAssertFalse(LayoutEdit.join(w[2], with: w[0], direction: .up, in: grid).automaticShape)
        XCTAssertFalse(LayoutEdit.move(w[2], toward: w[1], direction: .up, in: grid).automaticShape)
        XCTAssertFalse(LayoutEdit.toggleOrientation(of: w[0], in: grid)?.automaticShape ?? true)
        XCTAssertFalse(LayoutEdit.toggleAccordion(of: w[0], in: grid)?.automaticShape ?? true)
    }

    func testReturningInOrderGoesAfterTheWindowBeforeIt() {
        let w = ids(6)
        let home = Planner.gridLayout(w, columns: 3)
        // w2 left; the rest wrapped to [1 3 4][5 6]. Its old split is gone, its place in the order is not.
        let current = Planner.gridLayout(home.windowIDs.filter { $0 != w[1] }, columns: 3)
        let back = current.returning(w[1], home: home, inOrder: true)
        XCTAssertEqual(back.windowIDs, w)
        // The last window alone in its row: after the window before it.
        let tail = Planner.gridLayout(Array(w.prefix(4)), columns: 3)
        let lastBack = Planner.gridLayout(Array(w.prefix(3)), columns: 3).returning(w[3], home: tail, inOrder: true)
        XCTAssertEqual(lastBack.windowIDs, Array(w.prefix(4)))
        // The first window, with the one before it gone too: before the window after it.
        let first = Planner.gridLayout(Array(w[2...]), columns: 3).returning(w[0], home: home, inOrder: true)
        XCTAssertEqual(first.windowIDs, [w[0]] + Array(w[2...]))
    }

    /// A home from a custom layout is not taken back whole into the grid an explicit arrangement made since (and the other way round): the
    /// current layout stays the base, and the home only tells where the window returns.
    func testReturningKeepsTheCurrentStructureWhenTheMarkChanged() {
        let a = WindowID(1), b = WindowID(2)
        let custom = Layout(root: .split(.vertical, children: [.leaf(a), .leaf(b)], ratios: [0.3, 0.7]))
        let grid = Planner.gridLayout([a], columns: 2)
        let back = grid.returning(b, home: custom, inOrder: true, grid: true)
        XCTAssertTrue(back.automaticShape)
        XCTAssertEqual(back.gridRows?.rows, [[a, b]])
        XCTAssertEqual(back.returning([b], home: custom, inOrder: true, grid: true), back, "already back")
        XCTAssertTrue(grid.returning([b], home: custom, inOrder: true, grid: true).automaticShape)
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
}
