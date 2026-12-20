import CoreGraphics
import XCTest
@testable import LayoutCore
@testable import Operations

/// `max-columns` through an arrangement: minimums found while writing, windows joining and leaving, and what each kind of arrangement does to the layout.
final class GridArrangeTests: XCTestCase {
    var control: OperationControl!
    var knowledge: ConstraintKnowledge!
    let laptop = CGRect(x: 0, y: 33, width: 1470, height: 923)

    override func setUp() {
        super.setUp()
        control = OperationControl()
        knowledge = ConstraintKnowledge()
    }

    func ids(_ n: Int) -> [WindowID] { (1...n).map { WindowID(UInt32($0)) } }

    func system(_ count: Int, area: CGRect) -> FakeSystem {
        FakeSystem(windows: (1...count).map { window(UInt32($0), app: "app.\($0)", x: CGFloat($0) * 40) }, area: area)
    }

    func arrange(_ s: FakeSystem, columns: Int?, prior: Layout? = nil, rule: ArrangeOperation.ShapeRule = .follow, kind: String = "auto-refit",
                 configure: (inout PlannerOptions) -> Void = { _ in }, file: StaticString = #filePath, line: UInt = #line) -> (OperationResult, Layout?) {
        var options = PlannerOptions()
        options.maxColumns = columns
        configure(&options)
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: options,
                                  priorLayout: prior, kind: kind, sleep: { _ in })
        op.shapeRule = rule
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message, file: file, line: line)
        return (result, op.resultingLayout)
    }

    /// Minimums the apps show only once written: the four columns become 2 + 2 within the same arrangement instead of folding.
    func testMinimumsFoundWhileWritingTakeColumnsAwayInsteadOfFolding() throws {
        let s = system(4, area: laptop)
        for id in ids(4) { s.minimums[id] = CGSize(width: 500, height: 300) }
        let (_, layout) = arrange(s, columns: 4)
        let grid = try XCTUnwrap(layout)
        XCTAssertEqual(grid.gridRows?.rows, [[1, 2], [3, 4]].map { $0.map { WindowID(UInt32($0)) } })
        XCTAssertTrue(grid.automaticShape)
        for id in ids(4) {
            let frame = try XCTUnwrap(s.frames[id])
            XCTAssertEqual(frame.width, 735, accuracy: 1)
            XCTAssertEqual(frame.height, 461, accuracy: 1)
        }
        s.writes = []
        let (_, again) = arrange(s, columns: 4, prior: grid)
        XCTAssertEqual(again, grid)
        XCTAssertTrue(s.writes.isEmpty)
    }

    /// A display refit follows the columns that fit: wide → narrow → wide gives 4, then 2 + 2, then 4 again, and a repeat writes nothing.
    func testDisplayRefitsFollowTheColumnsThatFitBothWays() throws {
        let wide = CGRect(x: 0, y: 25, width: 2560, height: 1415)
        let s = system(4, area: wide)
        for id in ids(4) { s.minimums[id] = CGSize(width: 500, height: 300) }
        let w = ids(4)
        let (_, first) = arrange(s, columns: 4)
        XCTAssertEqual(first?.gridRows?.rows, [w])
        s.snap.workArea = laptop
        let (_, narrow) = arrange(s, columns: 4, prior: first)
        XCTAssertEqual(narrow?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        XCTAssertEqual(narrow?.automaticShape, true)
        s.snap.workArea = wide
        let (_, back) = arrange(s, columns: 4, prior: narrow)
        XCTAssertEqual(back?.gridRows?.rows, [w])
        s.writes = []
        let (_, again) = arrange(s, columns: 4, prior: back)
        XCTAssertEqual(again, back)
        XCTAssertTrue(s.writes.isEmpty)
    }

    /// A window that leaves a grid leaves no hole: the rest wrap in their order, and rows that keep their count keep their shares.
    func testWindowsLeavingAGridWrapTheRestInOrder() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let prior = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.25, 0.25]),
            .split(.horizontal, children: [.leaf(w[3]), .leaf(w[4])], ratios: [0.6, 0.4]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        s.gone = [w[1]]
        let (_, layout) = arrange(s, columns: 3, prior: prior)
        let rows = try XCTUnwrap(layout?.gridRows)
        XCTAssertEqual(rows.rows, [[w[0], w[2], w[3]], [w[4]]])
        XCTAssertEqual(rows.rowRatios[0], [0.5, 0.25, 0.25], "the first row still holds three")
        XCTAssertEqual(rows.columnRatios, [0.5, 0.5])
        XCTAssertEqual(s.frames[w[4]]?.width, laptop.width, "the last row divides its width among its own windows")
    }

    /// A custom layout (no mark) stays as it is when windows leave or join automatically.
    func testCustomLayoutsAreKeptByAutomaticArrangements() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let custom = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [1.0 / 3, 1.0 / 3, 1.0 / 3]),
            .split(.horizontal, children: [.leaf(w[3]), .leaf(w[4])], ratios: [0.5, 0.5]),
        ], ratios: [0.5, 0.5]))
        s.gone = [w[1]]
        let (_, layout) = arrange(s, columns: 3, prior: custom)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0], w[2]], [w[3], w[4]]])
        XCTAssertEqual(layout?.automaticShape, false)
    }

    /// The explicit arrangement rebuilds the grid from any layout, with even shares; edits keep what they made.
    func testTheExplicitArrangementRebuildsEvenFromACustomLayout() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let custom = Layout(root: .split(.horizontal, children: [
            .split(.vertical, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.3, 0.7]),
            .accordion(.horizontal, children: [.leaf(w[2]), .leaf(w[3]), .leaf(w[4])], ratios: [0.2, 0.3, 0.5]),
        ], ratios: [0.4, 0.6]))
        let (_, kept) = arrange(s, columns: 3, prior: custom, rule: .keep, kind: "edit:balance")
        XCTAssertEqual(kept?.root, custom.root)
        let (_, rebuilt) = arrange(s, columns: 3, prior: custom, rule: .rebuild, kind: "arrange")
        let rows = try XCTUnwrap(rebuilt?.gridRows)
        XCTAssertEqual(rows.rows, [[w[0], w[1], w[2]], [w[3], w[4]]])
        XCTAssertEqual(rows.rowRatios, [[1.0 / 3, 1.0 / 3, 1.0 / 3], [0.5, 0.5]])
        XCTAssertEqual(rows.columnRatios, [0.5, 0.5])
        XCTAssertEqual(rebuilt?.automaticShape, true)
        // Without the setting the explicit arrangement keeps the layout, as before.
        let (_, unchanged) = arrange(s, columns: nil, prior: custom, rule: .rebuild, kind: "arrange")
        XCTAssertEqual(unchanged?.root, custom.root)
    }

    /// A new window goes to the end of the order and the rows wrap; it never stacks into the leftover height below a short window.
    func testANewWindowWrapsInsteadOfStacking() throws {
        let area = CGRect(x: 0, y: 25, width: 2560, height: 1415)
        let s = system(4, area: area)
        let w = ids(4)
        s.fixed[w[0]] = CGSize(width: 700, height: 440)
        s.gone = [w[3]]
        let (_, first) = arrange(s, columns: 3)
        let grid = try XCTUnwrap(first)
        XCTAssertEqual(grid.gridRows?.rows, [[w[0], w[1], w[2]]])
        s.gone = []
        let (_, added) = arrange(s, columns: 3, prior: grid, kind: "auto-integrate")
        XCTAssertEqual(added?.gridRows?.rows, [[w[0], w[1], w[2]], [w[3]]])
        XCTAssertEqual(s.frames[w[3]]?.width, area.width)
        // Without the setting, the same window stacks below the short one, as before.
        s.gone = [w[3]]
        var plain = grid.marked(automaticShape: false)
        plain = arrange(s, columns: nil, prior: plain).1 ?? plain
        s.gone = []
        let (_, stacked) = arrange(s, columns: nil, prior: plain, kind: "auto-integrate")
        XCTAssertNil(stacked?.gridRows, "stacked below the short window")
    }

    /// One window per row with N 1, beyond the four-row bound of the first layout.
    func testOneColumnStacksEveryWindow() throws {
        let tall = CGRect(x: 0, y: 25, width: 1440, height: 2535)
        let s = system(5, area: tall)
        let (_, layout) = arrange(s, columns: 1)
        XCTAssertEqual(layout?.gridRows?.rows, ids(5).map { [$0] })
        XCTAssertEqual(Set(s.frames.values.map(\.width)), [tall.width])
    }

    /// Several windows joining at once go to the true end of the order, one after another, not each to the row with the fewest windows.
    func testABatchOfNewWindowsGoesToTheEndInOrder() throws {
        let s = system(6, area: laptop)
        let w = ids(6)
        let start = Planner.gridLayout(Array(w.prefix(4)), columns: 2)
        let (_, layout) = arrange(s, columns: 2, prior: start, kind: "auto-integrate")
        XCTAssertEqual(layout?.windowIDs, w)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]], [w[4], w[5]]])
        XCTAssertEqual(layout?.automaticShape, true)
    }

    /// A window leaving while another joins in the same arrangement: the rest close up and the new one ends the order.
    func testAWindowLeavingWhileAnotherJoinsKeepsTheOrder() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let start = Planner.gridLayout(Array(w.prefix(4)), columns: 2)
        s.gone = [w[0]]
        let (_, layout) = arrange(s, columns: 2, prior: start, kind: "auto-integrate")
        XCTAssertEqual(layout?.windowIDs, Array(w.dropFirst()))
        XCTAssertEqual(layout?.gridRows?.rows, [[w[1], w[2]], [w[3], w[4]]])
    }

    /// Overflow relief judges the grid the remaining windows would make: with the too-wide first window out, the other four take one row of
    /// four instead of 3 + 1 with the last one floated too.
    func testOverflowReliefWrapsTheRemainingWindowsBeforeJudging() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let s = system(5, area: area)
        let w = ids(5)
        let sizes = [CGSize(width: 1100, height: 100)] + Array(repeating: CGSize(width: 200, height: 590), count: 4)
        for (id, size) in zip(w, sizes) {
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
            s.minimums[id] = size
        }
        let flat: (inout PlannerOptions) -> Void = {
            $0.gap = 0; $0.gapVertical = 0; $0.outerLeft = 0; $0.outerTop = 0; $0.outerRight = 0; $0.outerBottom = 0; $0.accordionPadding = 30
        }
        let (_, first) = arrange(s, columns: 4, configure: flat)
        XCTAssertEqual(first?.gridRows?.rows, [Array(w.dropFirst())], "the four that fit share one row")
        XCTAssertEqual(first?.automaticShape, true)
        for id in w.dropFirst() { XCTAssertEqual(s.frames[id]?.width ?? 0, 250, accuracy: 1) }
        // The same through a saved grid that held all five.
        let (_, again) = arrange(s, columns: 4, prior: Planner.gridLayout(w, columns: 4), configure: flat)
        XCTAssertEqual(again?.gridRows?.rows, [Array(w.dropFirst())])
    }

    /// Relief leaves a custom layout's structure to itself: no rows are made for it.
    func testOverflowReliefDoesNotWrapACustomLayout() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let s = system(3, area: area)
        let w = ids(3)
        for id in w {
            let size = CGSize(width: 200, height: 590)
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
            s.minimums[id] = size
        }
        let custom = Layout(root: .split(.vertical, children: [.split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.5, 0.5]), .leaf(w[2])],
                                         ratios: [0.5, 0.5]))
        let (_, layout) = arrange(s, columns: 4, prior: custom) {
            $0.gap = 0; $0.gapVertical = 0; $0.outerLeft = 0; $0.outerTop = 0; $0.outerRight = 0; $0.outerBottom = 0
        }
        XCTAssertEqual(layout?.automaticShape, false)
        XCTAssertNotEqual(layout?.gridRows?.rows, [w], "not wrapped into one row")
    }

    /// The dialog region gives way when the columns that fit without it are the only ones that fit: four windows of minimum 400×200 on
    /// 1000×600 with a 250-point strip fit no count beside it and two without it. First arrangement, a saved grid, and minimums learned while
    /// writing alike.
    func testTheRegionGivesWayWhenNoColumnCountFitsBesideIt() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let w = ids(4)
        for (prior, known) in [(nil, true), (Planner.gridLayout(w, columns: 4), true), (nil, false)] as [(Layout?, Bool)] {
            knowledge = ConstraintKnowledge()
            let s = system(4, area: area)
            for id in w {
                let size = CGSize(width: 400, height: 200)
                s.minimums[id] = size
                if known {
                    knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                             spaceID: 7, workArea: area, tolerance: 1)
                }
            }
            var free = PlannerOptions()
            free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
            free.maxColumns = 4
            var reserved = free
            reserved.reservedRight = 250
            let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                      priorLayout: prior, kind: "arrange", sleep: { _ in })
            op.regionFallback = free
            op.shapeRule = .rebuild
            let result = op.run()
            let label = "prior \(prior != nil), known \(known)"
            XCTAssertEqual(result.outcome, .complete, label)
            XCTAssertTrue(op.regionDropped, label)
            XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]], label)
            let frames = w.compactMap { s.frames[$0] }
            for (i, f) in frames.enumerated() {
                XCTAssertGreaterThanOrEqual(f.width, 400 - 1, label)
                for g in frames[(i + 1)...] { XCTAssertFalse(f.insetBy(dx: 1, dy: 1).intersects(g), "\(label): \(f) overlaps \(g)") }
            }
        }
    }

    /// Windows coming back into an emptied grid (every window had left) take the current count, while a custom layout they bring back stays
    /// as it is.
    func testAGridReturningIntoAnEmptiedLayoutTakesTheCurrentCount() throws {
        let s = system(2, area: laptop)
        let w = ids(2)
        let empty = Planner.gridLayout(w, columns: 2).removing(Set(w))
        for (home, expected, marked) in [(Planner.gridLayout(w, columns: 2), [[w[0]], [w[1]]], true),
                                         (Layout(root: .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.3, 0.7])), nil, false)] {
            var options = PlannerOptions()
            options.maxColumns = 1
            let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: options,
                                      priorLayout: empty, kind: "auto-integrate", transform: { _, _, _ in home }, sleep: { _ in })
            op.shapeRule = .follow
            XCTAssertEqual(op.run().outcome, .complete)
            let layout = try XCTUnwrap(op.resultingLayout)
            XCTAssertEqual(layout.automaticShape, marked)
            if let expected { XCTAssertEqual(layout.gridRows?.rows, expected) } else { XCTAssertEqual(layout.root, home.root, "the custom layout stays") }
        }
    }

    /// Windows returning together into an emptied layout with the dialog region kept: the edit's result decides whether the region gives way,
    /// not the provisional grid built for the empty layout. A custom layout that fits beside the strip keeps it; a grid that fits only without
    /// it drops it.
    func testTheRegionIsJudgedOnTheReturningLayoutNotTheProvisionalGrid() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let w = ids(3)
        let sizes = [CGSize(width: 400, height: 600), CGSize(width: 200, height: 300), CGSize(width: 200, height: 300)]
        let custom = Layout(root: .split(.horizontal, children: [
            .leaf(w[0]), .split(.vertical, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]),
        ], ratios: [0.6, 0.4]))
        for (home, dropped) in [(custom, false), (Planner.gridLayout(w, columns: 3), true)] {
            knowledge = ConstraintKnowledge()
            let s = system(3, area: area)
            for (id, size) in zip(w, sizes) {
                s.minimums[id] = size
                knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                         spaceID: 7, workArea: area, tolerance: 1)
            }
            var free = PlannerOptions()
            free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
            free.maxColumns = 3
            var reserved = free
            reserved.reservedRight = 250
            let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                      priorLayout: Planner.gridLayout(w, columns: 3).removing(Set(w)), kind: "auto-integrate",
                                      transform: { _, _, _ in home }, sleep: { _ in })
            op.regionFallback = free
            op.shapeRule = .follow
            let label = home.automaticShape ? "grid" : "custom"
            XCTAssertEqual(op.run().outcome, .complete, label)
            XCTAssertEqual(op.regionDropped, dropped, label)
            XCTAssertEqual(op.resultingLayout?.automaticShape, home.automaticShape, label)
            if !dropped {
                XCTAssertEqual(op.resultingLayout?.root, custom.root, label)
                for id in w { XCTAssertLessThanOrEqual(s.frames[id]?.maxX ?? .infinity, 750 + 1, "\(label): beside the strip") }
            } else {
                XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [w], label)
            }
        }
    }

    /// An ordinary edit on an empty saved layout (`.keep`) still lets the region give way for the first layout, so the edit finds its neighbor.
    func testAnEditOnAnEmptyLayoutStillDropsTheRegionForTheFirstLayout() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let w = ids(2)
        let s = system(2, area: area)
        let sizes = [CGSize(width: 800, height: 600), CGSize(width: 100, height: 600)]
        s.frames[w[0]] = CGRect(x: 0, y: 0, width: 800, height: 600)
        s.frames[w[1]] = CGRect(x: 800, y: 0, width: 100, height: 600)
        for (id, size) in zip(w, sizes) {
            s.minimums[id] = size
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 3
        var reserved = free
        reserved.reservedRight = 250
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: Layout(root: nil), kind: "edit:swap", transform: { current, rects, shape in
                                      LayoutEdit.neighbor(of: w[0], direction: .right, rects: rects, layout: shape).map { LayoutEdit.swap(w[0], $0, in: current) }
                                  }, sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .keep
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.windowIDs, [w[1], w[0]])
    }
}
