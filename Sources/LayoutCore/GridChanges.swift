import CoreGraphics

/// Room in a `max-columns` grid that windows join and leave in place: at most `columns` windows to a row, and only rows that still hold every
/// window's minimum side by side without folding (`fits`, judged on the whole layout).
public struct GridRoom {
    public var columns: Int
    public var fits: (Layout) -> Bool
    /// The shares an arrangement would save after redistributing space from capped windows.
    public var savedLayout: (Layout) -> Layout = { $0 }

    public init(columns: Int, fits: @escaping (Layout) -> Bool) {
        self.columns = max(1, columns)
        self.fits = fits
    }
}

/// How windows join a `max-columns` grid in one arrangement: windows coming back to their homes first, then new windows, all at the end of
/// an automatic grid's order (`Layout.returning`, `Layout.gridAppending`), or into a custom layout taken back into an emptied one as placed
/// before (`Layout.gridAdding`, by `anchor` and `atEnd`).
public struct GridJoin: Equatable {
    /// Windows that left one home together and come back now (`ids`), and the others of that home still away (`away`): the home without those
    /// is the one taken back, so windows that left together come back one at a time each to their own row.
    public struct Return: Equatable {
        public var home: Layout
        public var ids: [WindowID]
        public var away: Set<WindowID>
        public init(home: Layout, ids: [WindowID], away: Set<WindowID> = []) {
            self.home = home
            self.ids = ids
            self.away = away
        }
    }

    /// In the order they are taken back.
    public var returns: [Return]
    /// New windows, in the order they join.
    public var added: [WindowID]
    /// For a custom layout only: the window the first new window goes beside (each next one beside the one before it).
    public var anchor: WindowID?
    /// For a custom layout only: `end`, new windows go to its true end.
    public var atEnd: Bool

    public init(returns: [Return] = [], added: [WindowID] = [], anchor: WindowID? = nil, atEnd: Bool = false) {
        self.returns = returns
        self.added = added
        self.anchor = anchor
        self.atEnd = atEnd
    }

    /// Places the windows of `eligible` (the windows the arrangement tiles, in its order) that `layout` lacks (`placing`).
    public func place(into layout: Layout, eligible: [WindowID], room: GridRoom) -> Layout {
        placing(into: layout, eligible: eligible, room: room).layout
    }

    /// Places the windows of `eligible` (the windows the arrangement tiles, in its order) that `layout` lacks: returning windows by their homes,
    /// then the new ones and any other, together at the end of an automatic grid's order. A window outside `eligible` takes no place, and a
    /// returning one counts as still away. `wrapped`: windows joined at the end of an automatic grid, new ones or returning ones that had
    /// neither their home nor a neighbor's row.
    public func placing(into layout: Layout, eligible: [WindowID], room: GridRoom) -> (layout: Layout, wrapped: Bool) {
        let tiled = Set(eligible)
        var (layout, wrapped) = restoring(into: layout, eligible: tiled, room: room)
        let present = Set(layout.windowIDs)
        var seen = present
        let new = (added + eligible).filter { tiled.contains($0) && seen.insert($0).inserted }
        guard !new.isEmpty else { return (layout, wrapped) }
        guard !layout.automaticShape else { return (layout.gridAppending(new, room: room), true) }
        var anchor = atEnd ? nil : anchor.flatMap { present.contains($0) ? $0 : nil }
        for id in new {
            layout = layout.gridAdding(id, beside: anchor, atEnd: atEnd, room: room)
            if !atEnd { anchor = id }
        }
        return (layout, wrapped)
    }

    /// Return only eligible windows. Without grid room a custom layout uses its own split axes.
    public func restoring(into layout: Layout, eligible tiled: Set<WindowID>, room: GridRoom?) -> (layout: Layout, wrapped: Bool) {
        var layout = layout
        var wrapped = false
        for group in returns {
            let present = Set(layout.windowIDs)
            let ids = group.ids.filter { tiled.contains($0) && !present.contains($0) }
            guard !ids.isEmpty else { continue }
            let away = group.away.union(group.ids).subtracting(ids).subtracting(present)
            let home = away.isEmpty ? group.home : group.home.removing(away)
            let placement = layout.placementReturning(ids, home: home, room: room, grid: true)
            wrapped = wrapped || placement.wrapped
            layout = placement.layout
        }
        return (layout, wrapped)
    }
}

/// An automatic `max-columns` grid changes only when windows join or leave: windows joining, or the last window in the order leaving, wrap
/// the grid again in its order as the explicit arrangement builds it; any other window leaving changes only its row.
extension Layout {
    /// Adds new windows at the end of the grid's order, all at once, and wraps the whole grid again in that order (`gridWrapped`), whatever
    /// window has focus. When no count has room for that, the rows stay, if none holds more than `room.columns`, and the new windows take new
    /// rows at the bottom, in their order wrapped as many to a row as have room; only when that has no room either is the grid wrapped at its
    /// widest row. A layout LazySpace did not build (a custom layout) takes each as a new window joins it (`gridAdding`).
    public func gridAppending(_ ids: [WindowID], room: GridRoom) -> Layout {
        var seen = Set(windowIDs)
        let new = ids.filter { seen.insert($0).inserted }
        guard !new.isEmpty else { return self }
        guard automaticShape, root == nil || gridRows != nil else {
            return new.reduce(self) { $0.gridAdding($1, beside: nil, atEnd: false, room: room) }
        }
        let order = windowIDs + new
        if let columns = Layout.wrapColumns(order, room: room, automaticShape: automaticShape) { return gridWrapped(order, columns: columns, room: room) }
        if let grid = GridShape(self), grid.rows.allSatisfy({ $0.count <= room.columns }) {
            for columns in stride(from: min(room.columns, new.count), through: 1, by: -1) {
                let below = grid.addingRows(Planner.gridRows(new, columns: columns))
                if room.fits(below) { return below }
            }
        }
        return gridWrapped(order, columns: nil, room: room)
    }

    /// The most columns, from `room.columns` down, whose grid of `order` (`Planner.gridRows`) has room; nil when none has.
    static func wrapColumns(_ order: [WindowID], room: GridRoom, automaticShape: Bool) -> Int? {
        stride(from: min(room.columns, order.count), through: 1, by: -1).first {
            room.fits(GridShape(order, columns: $0, automaticShape: automaticShape).layout)
        }
    }

    /// The grid of `order` with the short row on top (`Planner.gridRows`), with `columns` (nil: as many as this grid's widest row). The new rows
    /// take the shares of this grid's rows matched from the bottom (`sharesFollowing`). The rows keep their shares, and the windows their short
    /// heights, when there are as many rows. Without room for those, the rows divide their widths evenly, and then their heights.
    func gridWrapped(_ order: [WindowID], columns: Int?, room: GridRoom) -> Layout {
        guard !order.isEmpty else { return removing(Set(windowIDs)) }
        let old = gridRows
        let most = min(room.columns, order.count)
        let columns = columns ?? min(max(1, old?.rows.map(\.count).max() ?? most), most)
        var even = GridShape(order, columns: columns, automaticShape: automaticShape)
        guard let old else { return even.layout }
        var kept = even
        for (index, members) in kept.rows.enumerated() {
            let fromBottom = kept.rows.count - 1 - index
            guard fromBottom < old.rows.count else { continue }
            let j = old.rows.count - 1 - fromBottom
            if let shares = Layout.sharesFollowing(members, row: old.rows[j], ratios: old.rowRatios[j]) { kept.rowRatios[index] = shares }
        }
        if old.rows.count == kept.rows.count {
            kept.columnRatios = old.columnRatios
            kept.heights = leftoverHeights.filter { order.contains($0.key) }
            even.columnRatios = kept.columnRatios
            even.heights = kept.heights
        }
        let preferred = kept.layout
        if room.fits(preferred) { return preferred }
        let evenWidths = even.layout
        if evenWidths != preferred, room.fits(evenWidths) { return evenWidths }
        let fresh = GridShape(order, columns: columns, automaticShape: automaticShape).layout
        return fresh != evenWidths && room.fits(fresh) ? fresh : preferred
    }

    /// The shares a wrapped row of `members` takes from the row in its place: a row with as many windows takes its shares by position, a row
    /// that is it less windows keeps their shares among themselves, a row that is it followed by more windows takes those at the row's average
    /// share; nil to divide evenly.
    private static func sharesFollowing(_ members: [WindowID], row: [WindowID], ratios: [Double]) -> [Double]? {
        if members.count == row.count { return ratios }
        if members.count < row.count, row.filter(Set(members).contains) == members {
            return row.indices.filter { members.contains(row[$0]) }.map { ratios[$0] }
        }
        if members.count > row.count, Array(members.prefix(row.count)) == row {
            return (row.count..<members.count).reduce(ratios) { Layout.ratiosAdmitting($0, at: $1) }
        }
        return nil
    }

    /// Adds a new window to a custom layout (or any rows of windows). With `atEnd`, at the true end of the layout: the end of the bottom row
    /// when it has room, else a new row at the bottom. Otherwise beside `anchor` in its row when that row has room, else at the end of the row
    /// with the fewest windows among those with room (the lower row on a tie), else in a new row on top. A layout that is not rows of windows
    /// takes it as `inserting` does.
    func gridAdding(_ id: WindowID, beside anchor: WindowID?, atEnd: Bool, room: GridRoom) -> Layout {
        if windowIDs.contains(id) { return self }
        guard root != nil, let grid = GridShape(self) else { return inserting(id) }
        if atEnd {
            let last = grid.rows.count - 1
            return grid.joining(id, row: last, at: grid.rows[last].count, room: room) ?? grid.addingRow([id], at: grid.rows.count)
        }
        if let anchor, let row = grid.row(of: anchor),
           let next = grid.joining(id, row: row, at: grid.rows[row].firstIndex(of: anchor)! + 1, room: room) {
            return next
        }
        let open = grid.rows.indices.sorted { (grid.rows[$0].count, -$0) < (grid.rows[$1].count, -$1) }
        for row in open {
            if let next = grid.joining(id, row: row, at: grid.rows[row].count, room: room) { return next }
        }
        return grid.addingRow([id], at: 0)
    }

    /// Removes windows from the grid. When exactly one window leaves and it is the last in the order, the others are wrapped again in their
    /// order (`gridTailRemoved`). Otherwise each leaves its row, whose other windows keep their shares among themselves, and an emptied row
    /// goes; when exactly one window leaves a row of two or more and another row holds a single window, that window (the topmost such one)
    /// takes the leaving window's slot and share instead, and its row goes, provided the result fits `room`. Without `room`, windows are only
    /// removed.
    public func gridRemoving(_ gone: Set<WindowID>, room: GridRoom?) -> Layout {
        if let room, !gone.isEmpty {
            if let wrapped = gridTailRemoved(gone, room: room) { return wrapped }
            if let moved = gridCompacted(gone), room.fits(moved) { return moved }
        }
        return removing(gone)
    }

    /// The grid without its last window when exactly that window leaves, nil otherwise: wrapped again in its order (`gridWrapped`); when no
    /// count has room for that, only that window removed, if no row holds more than `room.columns` and the rows then have room; else the wrap
    /// at the widest row.
    func gridTailRemoved(_ gone: Set<WindowID>, room: GridRoom) -> Layout? {
        let order = windowIDs
        guard gone.intersection(order).count == 1, let last = order.last, gone.contains(last), order.count > 1, gridRows != nil else { return nil }
        let rest = Array(order.dropLast())
        if let columns = Layout.wrapColumns(rest, room: room, automaticShape: automaticShape) { return gridWrapped(rest, columns: columns, room: room) }
        let pruned = removing(gone)
        if pruned.gridRows?.rows.allSatisfy({ $0.count <= room.columns }) == true, room.fits(pruned) { return pruned }
        return gridWrapped(rest, columns: nil, room: room)
    }

    /// This grid with the shares its windows have in `current`, so an edit made since stays, however small: a row `current` holds as it is
    /// takes its shares; a row `current` holds less windows that left keeps the share those had here, and the others divide the rest as they do
    /// now. The rows' shares too when every row of `current` is the row here less windows that left. The layout itself when nothing differs
    /// beyond floating-point noise.
    /// After a tail removal, compare against the wrap so that automatic width changes do not overwrite
    /// the saved widths. Apply edits by position from the bottom when the number of windows matches.
    func keepingShares(of current: Layout, since wrapped: Layout? = nil) -> Layout {
        guard var grid = GridShape(self), let now = current.gridRows else { return normalized() }
        let then = wrapped?.gridRows
        func edited(_ shares: [Double], _ original: [Double]?) -> Bool {
            guard let original else { return true }
            return zip(shares, original).contains { abs($0 - $1) > 1e-9 }
        }
        var changed = false
        for (i, members) in grid.rows.enumerated() {
            let position = now.rows.count - (grid.rows.count - i)
            if then != nil, position >= 0, members.count == now.rows[position].count {
                if edited(now.rowRatios[position], then?.rowRatios[position]) {
                    grid.rowRatios[i] = now.rowRatios[position]
                    changed = true
                }
                continue
            }
            if let j = now.rows.firstIndex(of: members) {
                if now.rowRatios[j] != grid.rowRatios[i], edited(now.rowRatios[j], then?.rowRatios[j]) {
                    grid.rowRatios[i] = now.rowRatios[j]
                    changed = true
                }
                continue
            }
            // The same windows in the same order, less those that left.
            guard let j = now.rows.firstIndex(where: { !$0.isEmpty && members.filter(Set($0).contains) == $0 }),
                  edited(now.rowRatios[j], then?.rowRatios[j]) else { continue }
            let stayed = members.indices.filter { now.rows[j].contains(members[$0]) }
            let total = stayed.map { grid.rowRatios[i][$0] }.reduce(0, +)
            let sum = now.rowRatios[j].reduce(0, +)
            guard total > 0, sum > 0 else { continue }
            for (k, index) in stayed.enumerated() {
                let share = total * now.rowRatios[j][k] / sum
                if abs(share - grid.rowRatios[i][index]) > 1e-9 { grid.rowRatios[i][index] = share; changed = true }
            }
        }
        if grid.rows.count == now.rows.count, now.columnRatios != grid.columnRatios,
           then != nil || zip(now.rows, grid.rows).allSatisfy({ Set($0).isSubset(of: Set($1)) }),
           edited(now.columnRatios, then?.columnRatios) {
            grid.columnRatios = now.columnRatios
            changed = true
        }
        return changed ? grid.layout : normalized()
    }

    /// The grid without `gone` with a single window moved into the slot (`gridRemoving`), whether or not it fits; nil when that does not apply.
    func gridCompacted(_ gone: Set<WindowID>, keepHeights: Set<WindowID> = []) -> Layout? {
        let leaving = gone.intersection(windowIDs)
        guard leaving.count == 1, let id = leaving.first, let grid = GridShape(self), let row = grid.row(of: id), grid.rows[row].count >= 2,
              let single = grid.rows.indices.first(where: { $0 != row && grid.rows[$0].count == 1 }) else { return nil }
        var moved = grid
        let mover = grid.rows[single][0]
        moved.rows[row][grid.rows[row].firstIndex(of: id)!] = mover
        moved.rows.remove(at: single)
        moved.rowRatios.remove(at: single)
        moved.columnRatios.remove(at: single)
        var heights = removing(gone, keepHeights: keepHeights).leftoverHeights
        heights[mover] = nil
        moved.heights = heights
        return moved.layout
    }

    /// A window returning to an automatic grid whose current layout is not its home without it: beside its old neighbor when that neighbor's row
    /// has room, or in a row of its own where it was alone. Nil lets the caller add it as a new window.
    func gridReturning(_ id: WindowID, home: Layout, room: GridRoom) -> Layout? {
        if windowIDs.contains(id) { return self }
        guard home.automaticShape == automaticShape, let grid = GridShape(self), let homeRows = home.gridRows?.rows,
              let homeRow = homeRows.firstIndex(where: { $0.contains(id) }) else {
            return nil
        }
        let members = homeRows[homeRow]
        let k = members.firstIndex(of: id)!
        if members.count > 1 {
            let neighbors = [(k > 0 ? members[k - 1] : nil, true), (k + 1 < members.count ? members[k + 1] : nil, false)]
            for case let (neighbor?, after) in neighbors {
                guard let row = grid.row(of: neighbor) else { continue }
                let index = grid.rows[row].firstIndex(of: neighbor)! + (after ? 1 : 0)
                if let next = grid.joining(id, row: row, at: index, room: room) { return next }
            }
        } else {
            let below = homeRows[(homeRow + 1)...].joined().lazy.compactMap { grid.row(of: $0) }.first
            let above = homeRows[..<homeRow].joined().reversed().lazy.compactMap { grid.row(of: $0) }.first
            let next = grid.addingRow([id], at: below ?? above.map { $0 + 1 } ?? 0)
            if room.fits(next) { return next }
        }
        return nil
    }
}

/// A grid as rows of windows with their shares, rebuilt into a layout with the original's mark and short heights.
private struct GridShape {
    var rows: [[WindowID]]
    var rowRatios: [[Double]]
    var columnRatios: [Double]
    var heights: [WindowID: Double]
    let automaticShape: Bool

    /// The grid of `order` with this many columns (`Planner.gridRows`), every row and the rows dividing evenly.
    init(_ order: [WindowID], columns: Int, automaticShape: Bool) {
        rows = Planner.gridRows(order, columns: columns)
        rowRatios = rows.map { Array(repeating: 1 / Double($0.count), count: $0.count) }
        columnRatios = Array(repeating: 1 / Double(rows.count), count: rows.count)
        heights = [:]
        self.automaticShape = automaticShape
    }

    init?(_ layout: Layout) {
        guard let grid = layout.gridRows else { return nil }
        rows = grid.rows
        rowRatios = grid.rowRatios
        columnRatios = grid.columnRatios
        heights = layout.leftoverHeights
        automaticShape = layout.automaticShape
    }

    func row(of id: WindowID) -> Int? { rows.firstIndex { $0.contains(id) } }

    /// The window in `row` at `index`, weighted at the row's average share; nil when the row has no room.
    func joining(_ id: WindowID, row: Int, at index: Int, room: GridRoom) -> Layout? {
        guard rows[row].count < room.columns else { return nil }
        var next = self
        next.rows[row].insert(id, at: index)
        next.rowRatios[row] = Layout.ratiosAdmitting(rowRatios[row], at: index)
        let layout = next.layout
        return room.fits(layout) ? layout : nil
    }

    /// These rows added at the bottom, each dividing evenly and weighted at the rows' average share.
    func addingRows(_ rows: [[WindowID]]) -> Layout {
        var next = self
        for ids in rows {
            next.rows.append(ids)
            next.rowRatios.append(Array(repeating: 1 / Double(ids.count), count: ids.count))
            next.columnRatios = Layout.ratiosAdmitting(next.columnRatios, at: next.columnRatios.count)
        }
        return next.layout
    }

    /// A new row of these windows at `index`, weighted at the rows' average share.
    func addingRow(_ ids: [WindowID], at index: Int) -> Layout {
        var next = self
        next.rows.insert(ids, at: index)
        next.rowRatios.insert(Array(repeating: 1 / Double(ids.count), count: ids.count), at: index)
        next.columnRatios = Layout.ratiosAdmitting(columnRatios, at: index)
        return next.layout
    }

    var layout: Layout {
        func shares(_ ratios: [Double]) -> [Double] {
            let total = ratios.reduce(0, +)
            return total > 0 ? ratios.map { $0 / total } : Array(repeating: 1 / Double(ratios.count), count: ratios.count)
        }
        let nodes: [LayoutNode] = zip(rows, rowRatios).map { members, ratios in
            members.count == 1 ? .leaf(members[0]) : .split(.horizontal, children: members.map { .leaf($0) }, ratios: shares(ratios))
        }
        let root: LayoutNode? = nodes.count > 1 ? .split(.vertical, children: nodes, ratios: shares(columnRatios)) : nodes.first
        return Layout(root: root, leftoverHeights: heights, automaticShape: automaticShape).normalized()
    }
}
