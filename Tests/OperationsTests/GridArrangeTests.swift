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
                 recount: Bool = false, join: GridJoin? = nil,
                 configure: (inout PlannerOptions) -> Void = { _ in }, file: StaticString = #filePath, line: UInt = #line) -> (OperationResult, Layout?) {
        var options = PlannerOptions()
        options.maxColumns = columns
        configure(&options)
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: options,
                                  priorLayout: prior, kind: kind, sleep: { _ in })
        op.shapeRule = rule
        op.recountsGrid = recount
        op.gridJoin = join
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message, file: file, line: line)
        return (result, op.resultingLayout)
    }

    func testCappedSharesAreNotAppliedTwiceWhenTheMiddleWindowReturns() throws {
        let w = ids(3)
        let s = system(3, area: CGRect(x: 0, y: 0, width: 1600, height: 900))
        s.maximums[w[0]] = CGSize(width: 400, height: 900)
        let (_, home) = arrange(s, columns: 3)
        let widths: () -> [CGFloat] = { w.compactMap { s.frames[$0]?.width } }
        XCTAssertEqual(widths(), [400, 600, 600])
        s.gone = [w[1]]
        let (_, away) = arrange(s, columns: 3, prior: home)
        s.gone = []
        let join = GridJoin(returns: [.init(home: try XCTUnwrap(home), ids: [w[1]])])
        _ = arrange(s, columns: 3, prior: away, join: join)
        XCTAssertEqual(widths(), [400, 600, 600])
    }

    func testNonTailReturnAfterPackingACappedWindow() {
        let w = ids(5)
        let s = system(5, area: CGRect(x: 0, y: 0, width: 1400, height: 1200))
        let home = Planner.gridLayout(w, columns: 2)
        s.maximums[w[0]] = CGSize(width: 400, height: 1200)
        s.gone = [w[3]]
        let (_, away) = arrange(s, columns: 2, prior: home)
        s.gone = []
        let (_, back) = arrange(s, columns: 2, prior: away, join: GridJoin(returns: [.init(home: home, ids: [w[3]])]))
        XCTAssertEqual(back?.gridRows?.rows, home.gridRows?.rows)
    }

    func testShownDisplayRestoresACustomSplit() {
        let w = ids(2)
        let s = system(2, area: laptop)
        let home = Layout(root: .split(.vertical, children: w.map(LayoutNode.leaf), ratios: [0.3, 0.7]))
        let (_, back) = arrange(s, columns: 2, prior: home.removing([w[0]]), kind: "auto-arrive-shown",
                                join: GridJoin(returns: [.init(home: home, ids: [w[0]])]))
        XCTAssertEqual(back, home)
    }

    /// A later automatic arrangement of `layout` leaves it as it is: the same rows, nothing floated, nothing written.
    func assertStays(_ s: FakeSystem, _ layout: Layout?, configure: (inout PlannerOptions) -> Void = { _ in },
                     file: StaticString = #filePath, line: UInt = #line) {
        s.writes = []
        let (result, again) = arrange(s, columns: 2, prior: layout, configure: configure, file: file, line: line)
        XCTAssertEqual(again?.gridRows?.rows, layout?.gridRows?.rows, file: file, line: line)
        XCTAssertTrue(result.excluded.isEmpty, file: file, line: line)
        XCTAssertTrue(s.writes.isEmpty, file: file, line: line)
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

    /// A display refit follows the columns that fit: wide → narrow → wide gives 4, then 2 + 2, then 4 again, and a repeat writes nothing. Other
    /// automatic arrangements take fewer columns when the rows stop fitting, but never more: 2 + 2 stays on the wide display until a display fit.
    func testDisplayRefitsFollowTheColumnsThatFitBothWays() throws {
        let wide = CGRect(x: 0, y: 25, width: 2560, height: 1415)
        let s = system(4, area: wide)
        for id in ids(4) { s.minimums[id] = CGSize(width: 500, height: 300) }
        let w = ids(4)
        let (_, first) = arrange(s, columns: 4)
        XCTAssertEqual(first?.gridRows?.rows, [w])
        s.snap.workArea = laptop
        let (_, narrow) = arrange(s, columns: 4, prior: first, recount: true)
        XCTAssertEqual(narrow?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        XCTAssertEqual(narrow?.automaticShape, true)
        let (_, narrowed) = arrange(s, columns: 4, prior: first)
        XCTAssertEqual(narrowed?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]], "rows that stop fitting take fewer columns in any arrangement")
        s.snap.workArea = wide
        s.writes = []
        let (_, kept) = arrange(s, columns: 4, prior: narrow)
        XCTAssertEqual(kept, narrow, "an ordinary arrangement does not rebuild rows that fit")
        let (_, back) = arrange(s, columns: 4, prior: narrow, recount: true)
        XCTAssertEqual(back?.gridRows?.rows, [w])
        s.writes = []
        let (_, again) = arrange(s, columns: 4, prior: back, recount: true)
        XCTAssertEqual(again, back)
        XCTAssertTrue(s.writes.isEmpty)
    }

    /// A window that leaves a grid leaves its row: the others in the row keep their shares, and nothing slides from other rows.
    func testAWindowLeavingAGridLeavesOnlyItsRow() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let prior = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.25, 0.25]),
            .split(.horizontal, children: [.leaf(w[3]), .leaf(w[4])], ratios: [0.6, 0.4]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        s.gone = [w[1]]
        let (_, layout) = arrange(s, columns: 3, prior: prior)
        let rows = try XCTUnwrap(layout?.gridRows)
        XCTAssertEqual(rows.rows, [[w[0], w[2]], [w[3], w[4]]])
        XCTAssertEqual(rows.rowRatios[0][0], 2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(rows.rowRatios[1], [0.6, 0.4])
        XCTAssertEqual(rows.columnRatios, [0.5, 0.5])
    }

    /// E/AB/CD less C is AB/ED when E fits beside D, and E/AB/D when it does not.
    func testASingleWindowTakesTheSlotOnlyWhereItFits() throws {
        let w = ids(5)
        let prior = Layout(root: .split(.vertical, children: [
            .leaf(w[4]),
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.5, 0.5]),
            .split(.horizontal, children: [.leaf(w[2]), .leaf(w[3])], ratios: [0.5, 0.5]),
        ], ratios: [1.0 / 3, 1.0 / 3, 1.0 / 3]), automaticShape: true)
        let s = system(5, area: laptop)
        s.gone = [w[2]]
        let (_, moved) = arrange(s, columns: 2, prior: prior)
        XCTAssertEqual(moved?.gridRows?.rows, [[w[0], w[1]], [w[4], w[3]]])
        knowledge = ConstraintKnowledge()
        let wide = system(5, area: laptop)
        wide.gone = [w[2]]
        knowledge.recordPushback(id: w[4], requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(x: 0, y: 0, width: 1400, height: 100),
                                 spaceID: 7, workArea: laptop, tolerance: 1)
        wide.minimums[w[4]] = CGSize(width: 1400, height: 100)
        wide.frames[w[4]] = CGRect(x: 0, y: 33, width: 1400, height: 300)
        let (_, kept) = arrange(wide, columns: 2, prior: prior)
        XCTAssertEqual(kept?.gridRows?.rows, [[w[4]], [w[0], w[1]], [w[3]]])
    }

    /// Where windows went stays: later automatic arrangements write nothing and keep AB/C and AB/ED (a moved window).
    func testLaterAutomaticArrangementsKeepWhereWindowsWent() throws {
        let w = ids(5)
        for prior in [Layout(root: .split(.vertical, children: [.split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.5, 0.5]), .leaf(w[2])],
                                                ratios: [0.5, 0.5]), automaticShape: true),
                      Layout(root: .split(.vertical, children: [.split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.5, 0.5]),
                                                                .split(.horizontal, children: [.leaf(w[4]), .leaf(w[3])], ratios: [0.5, 0.5])],
                                                ratios: [0.5, 0.5]), automaticShape: true)] {
            let s = system(5, area: laptop)
            s.gone = Set(w).subtracting(prior.windowIDs)
            let (_, first) = arrange(s, columns: 2, prior: prior)
            XCTAssertEqual(first, prior)
            s.writes = []
            for kind in ["auto-refit", "auto-reconcile"] {
                let (_, again) = arrange(s, columns: 2, prior: first, kind: kind)
                XCTAssertEqual(again, prior, kind)
            }
            XCTAssertTrue(s.writes.isEmpty)
        }
    }

    /// Rows that stop fitting side by side are built again in their order when that grid fits, even at the same count: [1 2 3][4] with
    /// 1–3 too wide for one row is [1][2 3 4], not a folded row.
    func testRowsThatStopFittingAreRebuiltWhereTheGridFits() throws {
        let w = ids(4)
        let sizes = [CGSize(width: 600, height: 300), CGSize(width: 600, height: 300), CGSize(width: 600, height: 300), CGSize(width: 200, height: 300)]
        let s = system(4, area: laptop)
        for (id, size) in zip(w, sizes) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: CGPoint(x: 0, y: 33), size: size)
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: laptop, tolerance: 1)
        }
        let local = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [1.0 / 3, 1.0 / 3, 1.0 / 3]), .leaf(w[3]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        let (_, layout) = arrange(s, columns: 3, prior: local)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2], w[3]]])
    }

    func testTailReturnDoesNotMistakeACappedWidthForAResize() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1200)
        let w = ids(5)
        let s = system(5, area: area)
        let home = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.8, 0.2]),
            .leaf(w[2]),
            .split(.horizontal, children: [.leaf(w[3]), .leaf(w[4])], ratios: [0.5, 0.5]),
        ], ratios: [0.3, 0.3, 0.4]), automaticShape: true)
        s.maximums[w[1]] = CGSize(width: 400, height: 1200)
        s.gone = [w[4]]
        let (_, away) = arrange(s, columns: 2, prior: home)
        XCTAssertEqual(s.frames[w[1]]?.width, 400)
        XCTAssertEqual(away?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        s.gone = []
        let join = GridJoin(returns: [.init(home: home, ids: [w[4]])])
        let (_, back) = arrange(s, columns: 2, prior: away, join: join)
        XCTAssertEqual(back?.gridRows?.rows, home.gridRows?.rows)
        XCTAssertEqual(s.frames[w[0]]?.width, 1120)
        XCTAssertEqual(s.frames[w[1]]?.width, 280)
    }

    func testDiscoveringHeightCanRestoreTheWiderRowsWhenNoRegularGridFits() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        for id in w {
            let known = id == w[3] ? CGSize(width: 1380, height: 150) : CGSize(width: 300, height: 300)
            s.minimums[id] = id == w[3] ? CGSize(width: 1380, height: 350) : known
            s.frames[id] = CGRect(x: 0, y: 0, width: 1400, height: 400)
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50),
                                     actual: CGRect(origin: .zero, size: known), spaceID: 7, workArea: area, tolerance: 1)
        }
        let prior = Planner.gridLayout(Array(w.prefix(3)), columns: 2)
        let (_, layout) = arrange(s, columns: 2, prior: prior, kind: "auto-integrate")
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        XCTAssertLessThanOrEqual(try XCTUnwrap(s.frames[w[2]]).maxY, try XCTUnwrap(s.frames[w[3]]).minY)
    }

    /// A joining window whose minimum comes to light while writing is placed again by the same rule before anything floats: A/BC with D is
    /// AB/CD, and D, at least 1380 wide on 1400 × 1100, shares no row, while one column of four is too tall, so no count holds the grid
    /// wrapped again: the rows stay and D takes a row of its own at the bottom, A/BC/D.
    func testAJoiningWindowFoundTooWideIsPlacedAgainBeforeAnythingFloats() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        let sizes = [CGSize(width: 900, height: 350), CGSize(width: 300, height: 350), CGSize(width: 300, height: 350)]
        for (id, size) in zip(w, sizes) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: 1400, height: 400))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        s.minimums[w[3]] = CGSize(width: 1380, height: 300)
        s.frames[w[3]] = CGRect(x: 0, y: 0, width: 1380, height: 400)
        s.focused = w[0]
        let (result, layout) = arrange(s, columns: 2, prior: Planner.gridLayout(Array(w.prefix(3)), columns: 2), kind: "auto-integrate")
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        XCTAssertTrue(result.excluded.isEmpty)
        assertStays(s, layout)
    }

    /// Where a count does hold it (1400 × 1600: one column of four fits), the grid is wrapped again to that count, A/B/C/D, as after Arrange Now.
    func testAJoiningWindowFoundTooWideWrapsToACountThatHasRoom() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1600)
        let w = ids(4)
        let s = system(4, area: area)
        let sizes = [CGSize(width: 900, height: 350), CGSize(width: 300, height: 350), CGSize(width: 300, height: 350)]
        for (id, size) in zip(w, sizes) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: 1400, height: 400))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        s.minimums[w[3]] = CGSize(width: 1380, height: 300)
        s.frames[w[3]] = CGRect(x: 0, y: 0, width: 1380, height: 400)
        s.focused = w[0]
        let (result, layout) = arrange(s, columns: 2, prior: Planner.gridLayout(Array(w.prefix(3)), columns: 2), kind: "auto-integrate")
        XCTAssertEqual(layout?.gridRows?.rows, w.map { [$0] })
        XCTAssertTrue(result.excluded.isEmpty)
    }

    /// The last window leaving where no count holds the rest wrapped again: on 1400 × 1100 without gaps, AB/CD less D with A, B, C at least
    /// 700, 600, 1000 wide and 450 high would be A/BC, whose BC overlaps by 200 points, and one column of three is too tall, so AB/C stays.
    func testTheLastWindowLeavingKeepsTheRowsWhenNoCountHoldsTheRest() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(3)
        let s = system(3, area: area)
        for (id, width) in zip(w, [700.0, 600, 1000]) {
            let size = CGSize(width: width, height: 450)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: width, height: 500))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        let prior = Planner.gridLayout(w + [WindowID(9)], columns: 2)
        let (result, layout) = arrange(s, columns: 2, prior: prior, kind: "auto-integrate") { options in
            options.gap = 0; options.gapVertical = 0; options.outerLeft = 0; options.outerTop = 0; options.outerRight = 0; options.outerBottom = 0
        }
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0], w[1]], [w[2]]])
        XCTAssertTrue(result.excluded.isEmpty)
        assertStays(s, layout) { options in
            options.gap = 0; options.gapVertical = 0; options.outerLeft = 0; options.outerTop = 0; options.outerRight = 0; options.outerBottom = 0
        }
    }

    /// The same when a wide window keeps the rest from any count: A/BC/DE less E with A at least 1380 wide on 1400 × 1100 would be AB/CD or
    /// A/B/C/D, neither of which fits, so the rows stay without E, A/BC/D.
    func testTheLastWindowLeavingBesideAWideWindowKeepsTheRows() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        for (id, width) in zip(w, [1380.0, 300, 300, 300]) {
            let size = CGSize(width: width, height: 300)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: width, height: 340))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        let prior = Planner.gridLayout(w + [WindowID(9)], columns: 2)
        XCTAssertEqual(prior.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3], WindowID(9)]])
        let (result, layout) = arrange(s, columns: 2, prior: prior, kind: "auto-integrate")
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        XCTAssertTrue(result.excluded.isEmpty)
        assertStays(s, layout)
    }

    /// A window coming back whose home no longer holds it with what is known now goes where there is room instead: AD/BC less D is A/BC, and D,
    /// found at least 1380 wide on 1400 × 1100 while writing, has no room beside A either, so it joins at the end; no count holds the grid
    /// wrapped again, so the rows stay and D takes a row of its own at the bottom (A/BC/D) rather than its home or floating.
    func testAReturningWindowWhoseHomeNoLongerFitsGoesWhereThereIsRoom() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        for (id, size) in zip(w, [CGSize(width: 900, height: 350), CGSize(width: 300, height: 350), CGSize(width: 300, height: 350)]) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: 1400, height: 400))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        s.minimums[w[3]] = CGSize(width: 1380, height: 300)
        s.frames[w[3]] = CGRect(x: 0, y: 0, width: 1380, height: 400)
        let home = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[3])], ratios: [0.5, 0.5]),
            .split(.horizontal, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        let join = GridJoin(returns: [.init(home: home, ids: [w[3]])])
        let (result, layout) = arrange(s, columns: 2, prior: home.removing([w[3]]), kind: "auto-integrate", join: join)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        XCTAssertFalse(result.excluded.contains { $0.window.id == w[3] })
        assertStays(s, layout)
    }

    /// Known before the arrangement, the same minimum places D in a row of its own at the bottom at once.
    func testAReturningWindowWhoseHomeIsKnownNotToFitGoesWhereThereIsRoom() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        let sizes = [CGSize(width: 900, height: 350), CGSize(width: 300, height: 350), CGSize(width: 300, height: 350), CGSize(width: 1380, height: 300)]
        for (id, size) in zip(w, sizes) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: 1400, height: 400))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        let home = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[3])], ratios: [0.5, 0.5]),
            .split(.horizontal, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        let join = GridJoin(returns: [.init(home: home, ids: [w[3]])])
        let (_, layout) = arrange(s, columns: 2, prior: home.removing([w[3]]), kind: "auto-integrate", join: join)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]], [w[3]]])
        assertStays(s, layout)
    }

    /// A home with no room is declined only for a place that has room: in AB/CD on 1400 × 600 with every window at least 350 high, nothing
    /// fits side by side, and D comes back to its home as before rather than into a row of its own.
    func testAHomeWithoutRoomIsStillTakenBackWhenNothingElseHasRoom() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 600)
        let w = ids(4)
        let s = system(4, area: area)
        for id in w {
            let size = CGSize(width: 300, height: 350)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: 700, height: 350))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        let home = Planner.gridLayout(w, columns: 2)
        let join = GridJoin(returns: [.init(home: home, ids: [w[3]])])
        let (_, layout) = arrange(s, columns: 2, prior: home.removing([w[3]]), kind: "auto-integrate", join: join)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
    }

    /// The region also gives way when another row does not fit beside it; a joining window is then placed again without it even though the
    /// rows it made fit: BC (too wide beside the strip)/A with D at the end is BC/AD.
    func testAJoiningWindowIsPlacedAgainWheneverTheRegionGivesWay() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 1100)
        let w = ids(4)
        let s = system(4, area: area)
        for (id, width) in zip(w, [500.0, 650, 650, 800]) {
            let size = CGSize(width: width, height: 350)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: width, height: 375))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 2
        var reserved = free
        reserved.reservedRight = 150
        let prior = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]), .leaf(w[0]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        s.focused = w[0]
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: prior, kind: "auto-integrate", sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .follow
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[1], w[2]], [w[0], w[3]]])
    }

    /// An arrangement with the 150-point strip on the right of 1400 × `height`, no gaps, `max-columns = 2`, over windows of these known minimums
    /// (`learned`: wider minimums the apps show only once written), the prior layout, and the focused window.
    private func reservedArrangement(height: Double, widths: [Double], learned: [Int: Double] = [:], prior: Layout, focused: Int) -> ArrangeOperation {
        let area = CGRect(x: 0, y: 0, width: 1400, height: height)
        let w = ids(widths.count)
        let s = system(widths.count, area: area)
        for (i, (id, width)) in zip(w, widths).enumerated() {
            let size = CGSize(width: width, height: 350)
            s.minimums[id] = CGSize(width: learned[i] ?? width, height: 350)
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: learned[i] ?? width, height: 375))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 2
        var reserved = free
        reserved.reservedRight = 150
        s.focused = w[focused]
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: prior, kind: "auto-integrate", sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .follow
        return op
    }

    /// Once the strip gives way in the first plan, a joining window is placed afresh in the whole area, up to `max-columns`, not held to the
    /// columns of the layout made beside the strip: A alone with D (at least 1260 wide) is AD, not A/D.
    func testAJoiningWindowTakesTheWidthTheRegionGaveUp() throws {
        let w = ids(2)
        let op = reservedArrangement(height: 750, widths: [130, 1260], prior: Planner.gridLayout([w[0]], columns: 2), focused: 0)
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0], w[1]]])
    }

    /// The strip giving way while writing (C found 650 wide, so BC no longer fits beside it) places the joining window afresh too: BC/AD in
    /// the whole area.
    func testAJoiningWindowIsPlacedAgainWhenTheRegionGivesWayWhileWriting() throws {
        let w = ids(4)
        let prior = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]), .leaf(w[0]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        let op = reservedArrangement(height: 1100, widths: [500, 650, 550, 800], learned: [2: 650], prior: prior, focused: 0)
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[1], w[2]], [w[0], w[3]]])
    }

    /// The region gives way in the first plan when a joining window fits only without it; the window is then placed again by the same rule:
    /// BC/A with D at the end fits only without the 150-point strip, so it is BC/AD, not folded.
    func testAJoiningWindowIsPlacedAgainOnceTheRegionGivesWay() throws {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 750)
        let w = ids(4)
        let s = system(4, area: area)
        for (id, width) in zip(w, [500.0, 650, 550, 800]) {
            let size = CGSize(width: width, height: 350)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: CGSize(width: width, height: 375))
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 2
        var reserved = free
        reserved.reservedRight = 150
        let prior = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[1]), .leaf(w[2])], ratios: [0.5, 0.5]), .leaf(w[0]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        s.focused = w[0]
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: prior, kind: "auto-integrate", sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .follow
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[1], w[2]], [w[0], w[3]]])
    }

    /// A join that wraps the grid again lets the strip give way when it costs columns, as the explicit arrangement does: A/B/C with D, four
    /// windows at least 650 wide, is A/B/C/D beside the strip but AB/CD without it, the grid Arrange Now builds.
    func testAJoinWrapsToTheCountTheExplicitArrangementTakes() throws {
        let w = ids(4)
        let prior = Planner.gridLayout(Array(w.prefix(3)), columns: 1)
        let joining = reservedArrangement(height: 1500, widths: [650, 650, 650, 650], prior: prior, focused: 0)
        XCTAssertEqual(joining.run().outcome, .complete)
        XCTAssertTrue(joining.regionDropped)
        XCTAssertEqual(joining.resultingLayout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        knowledge = ConstraintKnowledge()
        let explicit = reservedArrangement(height: 1500, widths: [650, 650, 650, 650], prior: prior, focused: 0)
        explicit.shapeRule = .rebuild
        XCTAssertEqual(explicit.run().outcome, .complete)
        XCTAssertTrue(explicit.regionDropped)
        XCTAssertEqual(explicit.resultingLayout?.gridRows?.rows, joining.resultingLayout?.gridRows?.rows)
    }

    /// The last window leaving wraps the rest again the same way: A/B/C/X less X, three windows at least 650 wide, is A/BC without the strip.
    func testTheLastWindowLeavingWrapsToTheCountTheExplicitArrangementTakes() throws {
        let w = ids(3)
        let op = reservedArrangement(height: 1500, widths: [650, 650, 650], prior: Planner.gridLayout(w + [WindowID(9)], columns: 1), focused: 0)
        XCTAssertEqual(op.run().outcome, .complete)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
    }

    /// A returning window with neither its home nor a neighbor's row joins at the end as a new window does, and lets the strip give way the
    /// same way: A/B/C with D back from a home whose other window (9) is gone is AB/CD without the strip, not A/B/C/D beside it.
    func testAReturnJoiningAtTheEndWrapsToTheCountTheExplicitArrangementTakes() throws {
        let w = ids(4)
        let op = reservedArrangement(height: 1500, widths: [650, 650, 650, 650], prior: Planner.gridLayout(Array(w.prefix(3)), columns: 1), focused: 0)
        op.gridJoin = GridJoin(returns: [.init(home: Planner.gridLayout([WindowID(9), w[3]], columns: 2), ids: [w[3]])])
        XCTAssertEqual(op.run().outcome, .complete)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
    }

    /// The same into an emptied layout: A, B, C, D back, each from such a home, are AB/CD without the strip.
    func testReturnsIntoAnEmptiedLayoutWrapToTheCountTheExplicitArrangementTakes() throws {
        let w = ids(4)
        let op = reservedArrangement(height: 1500, widths: [650, 650, 650, 650], prior: Layout(root: nil, automaticShape: true), focused: 0)
        op.gridJoin = GridJoin(returns: w.enumerated().map { i, id in
            .init(home: Planner.gridLayout([WindowID(UInt32(90 + i)), id], columns: 2), ids: [id])
        })
        XCTAssertEqual(op.run().outcome, .complete)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
    }

    /// An emptied layout that no window tiled here comes back to keeps the first layout: the grid of its windows in their order, not the new
    /// windows joining one by one.
    func testAnEmptiedLayoutNoWindowComesBackToKeepsTheFirstLayout() throws {
        let s = system(3, area: laptop)
        let w = ids(3), gone = WindowID(9)
        let join = GridJoin(returns: [.init(home: Planner.gridLayout([gone], columns: 2), ids: [gone])], added: w)
        let (_, layout) = arrange(s, columns: 2, prior: Layout(root: nil, automaticShape: true), kind: "auto-integrate", join: join)
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
    }

    /// A custom layout taken back whole into an emptied layout stays custom when minimums found while writing no longer fit it: it is never
    /// rebuilt as the grid.
    func testACustomHomeBackInAnEmptiedLayoutIsNotRebuiltAsTheGrid() throws {
        let s = system(2, area: laptop)
        let w = ids(2)
        for (id, size) in zip(w, [CGSize(width: 600, height: 300), CGSize(width: 1000, height: 300)]) {
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: CGPoint(x: 0, y: 33), size: CGSize(width: size.width, height: 400))
        }
        let custom = Layout(root: .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1])], ratios: [0.5, 0.5]))
        let join = GridJoin(returns: [.init(home: custom, ids: w)])
        var options = PlannerOptions()
        options.maxColumns = 2
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: options,
                                  priorLayout: Layout(root: nil, automaticShape: true), kind: "auto-integrate", sleep: { _ in })
        op.gridJoin = join
        _ = op.run()
        XCTAssertEqual(op.resultingLayout?.automaticShape ?? false, false)
        XCTAssertNotEqual(op.resultingLayout?.gridRows?.rows, [[w[0]], [w[1]]])
    }

    /// A lower maximum rebuilds an automatic grid's rows that hold too many, in their order; a higher one rebuilds nothing.
    func testALowerMaximumRebuildsRowsThatHoldTooMany() throws {
        let s = system(3, area: laptop)
        let w = ids(3)
        let row = Planner.gridLayout(w, columns: 3)
        let (_, lowered) = arrange(s, columns: 2, prior: row)
        XCTAssertEqual(lowered?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        let (_, raised) = arrange(s, columns: 3, prior: lowered)
        XCTAssertEqual(raised, lowered)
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

    /// The explicit arrangement rebuilds the grid from any layout, with even shares and the short row on top, and a second one changes
    /// nothing; edits keep what they made.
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
        XCTAssertEqual(rows.rows, [[w[0], w[1]], [w[2], w[3], w[4]]])
        XCTAssertEqual(rows.rowRatios, [[0.5, 0.5], [1.0 / 3, 1.0 / 3, 1.0 / 3]])
        XCTAssertEqual(rows.columnRatios, [0.5, 0.5])
        XCTAssertEqual(rebuilt?.automaticShape, true)
        s.writes = []
        let (_, again) = arrange(s, columns: 3, prior: rebuilt, rule: .rebuild, kind: "arrange")
        XCTAssertEqual(again, rebuilt)
        XCTAssertTrue(s.writes.isEmpty)
        // A grid whose windows went elsewhere is rebuilt in its order: E/CD/AB of N 2 stays E/CD/AB.
        let local = Planner.gridLayout([w[4], w[2], w[3], w[0], w[1]], columns: 2)
        let (_, order) = arrange(s, columns: 2, prior: local, rule: .rebuild, kind: "arrange")
        XCTAssertEqual(order?.gridRows?.rows, [[w[4]], [w[2], w[3]], [w[0], w[1]]])
        // Without the setting the explicit arrangement keeps the layout, as before.
        let (_, unchanged) = arrange(s, columns: nil, prior: custom, rule: .rebuild, kind: "arrange")
        XCTAssertEqual(unchanged?.root, custom.root)
    }

    /// A new window joins at the end and the grid is wrapped again; it never stacks into the leftover height below a short window.
    func testANewWindowStartsARowInsteadOfStacking() throws {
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
        XCTAssertEqual(added?.gridRows?.rows, [[w[0]], [w[1], w[2], w[3]]])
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

    /// Several windows joining at once go to the end together, whatever has focus, and the grid is wrapped again once: AB/CD with E and F is
    /// AB/CD/EF, and A/BC with D beside the focused A is AB/CD.
    func testABatchOfNewWindowsGoesToTheEndTogether() throws {
        let w = ids(6)
        let start = Planner.gridLayout(Array(w.prefix(4)), columns: 2)
        let s = system(6, area: laptop)
        let (_, layout) = arrange(s, columns: 2, prior: start, kind: "auto-integrate")
        XCTAssertEqual(layout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]], [w[4], w[5]]])
        XCTAssertEqual(layout?.automaticShape, true)
        let room = Planner.gridLayout(Array(w.prefix(3)), columns: 2)
        let focusedSystem = system(4, area: laptop)
        focusedSystem.focused = w[0]
        let (_, focused) = arrange(focusedSystem, columns: 2, prior: room, kind: "auto-integrate")
        XCTAssertEqual(focused?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
    }

    /// The last window in the order leaving wraps the rest again: AB/CD less D is A/BC, and A/BC/DE less E is AB/CD.
    func testTheLastWindowLeavingWrapsTheRestAgain() throws {
        let w = ids(5)
        let s = system(5, area: laptop)
        s.gone = [w[3], w[4]]
        let (_, three) = arrange(s, columns: 2, prior: Planner.gridLayout(Array(w.prefix(4)), columns: 2))
        XCTAssertEqual(three?.gridRows?.rows, [[w[0]], [w[1], w[2]]])
        s.gone = [w[4]]
        let (_, four) = arrange(s, columns: 2, prior: Planner.gridLayout(w, columns: 2))
        XCTAssertEqual(four?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
    }

    /// A window leaving while another joins in the same arrangement: the one leaves its row, and the new one joins at the end.
    func testAWindowLeavingWhileAnotherJoins() throws {
        let s = system(5, area: laptop)
        let w = ids(5)
        let start = Planner.gridLayout(Array(w.prefix(4)), columns: 2)
        s.gone = [w[0]]
        let (_, layout) = arrange(s, columns: 2, prior: start, kind: "auto-integrate")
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

    /// The same for an automatic grid that rows no longer fit beside the strip (`.follow`, no display fit): the region gives way, and the rows
    /// are judged in the area without it, so one row of four becomes 2 + 2 instead of staying folded.
    func testTheRegionGivesWayForAFollowedGridAndItsRowsAreJudgedWithoutIt() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let w = ids(4)
        let s = system(4, area: area)
        for id in w {
            let size = CGSize(width: 400, height: 200)
            s.minimums[id] = size
            s.frames[id] = CGRect(origin: .zero, size: size)
            knowledge.recordPushback(id: id, requested: CGRect(x: 0, y: 0, width: 50, height: 50), actual: CGRect(origin: .zero, size: size),
                                     spaceID: 7, workArea: area, tolerance: 1)
        }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 4
        var reserved = free
        reserved.reservedRight = 250
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: Planner.gridLayout(w, columns: 4), kind: "auto-refit", sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .follow
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0], w[1]], [w[2], w[3]]])
        let frames = w.compactMap { s.frames[$0] }
        for (i, f) in frames.enumerated() {
            for g in frames[(i + 1)...] { XCTAssertFalse(f.insetBy(dx: 1, dy: 1).intersects(g), "\(f) overlaps \(g)") }
        }
    }

    /// Minimums found while writing: [1 2 3][4] no longer fits, two columns would fit beside the strip and three only without it. The region
    /// gives way first, and the grid is built again at the same count, [1][2 3 4], rather than left as a folded row.
    func testMinimumsFoundWhileWritingJudgeTheGridWithoutTheRegionItDropped() throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let w = ids(4)
        let s = system(4, area: area)
        for (id, width) in zip(w, [400.0, 350, 350, 100]) { s.minimums[id] = CGSize(width: width, height: 200) }
        var free = PlannerOptions()
        free.gap = 0; free.gapVertical = 0; free.outerLeft = 0; free.outerTop = 0; free.outerRight = 0; free.outerBottom = 0
        free.maxColumns = 3
        var reserved = free
        reserved.reservedRight = 250
        let local = Layout(root: .split(.vertical, children: [
            .split(.horizontal, children: [.leaf(w[0]), .leaf(w[1]), .leaf(w[2])], ratios: [1.0 / 3, 1.0 / 3, 1.0 / 3]), .leaf(w[3]),
        ], ratios: [0.5, 0.5]), automaticShape: true)
        let op = ArrangeOperation(system: s, control: control, knowledge: knowledge, limits: OperationLimits(settleDelay: 0), options: reserved,
                                  priorLayout: local, kind: "auto-refit", sleep: { _ in })
        op.regionFallback = free
        op.shapeRule = .follow
        let result = op.run()
        XCTAssertEqual(result.outcome, .complete, result.message)
        XCTAssertTrue(op.regionDropped)
        XCTAssertEqual(op.resultingLayout?.gridRows?.rows, [[w[0]], [w[1], w[2], w[3]]])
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
