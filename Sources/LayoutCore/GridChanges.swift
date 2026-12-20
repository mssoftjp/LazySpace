import CoreGraphics

/// Room in a `max-columns` grid that windows join and leave in place: at most `columns` windows to a row, and only rows that still hold every
/// window's minimum side by side without folding (`fits`, judged on the whole layout).
public struct GridRoom {
    public var columns: Int
    public var fits: (Layout) -> Bool
    public init(columns: Int, fits: @escaping (Layout) -> Bool) {
        self.columns = max(1, columns)
        self.fits = fits
    }
}

/// How windows join an automatic `max-columns` grid in one arrangement: windows coming back to their homes first, then new windows, each placed
/// where the grid has room (`Layout.returning`, `Layout.gridAdding`).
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
    /// The window the first new window goes beside (each next one beside the one before it); nil, or not in the grid, joins where there is room.
    public var anchor: WindowID?
    /// `end`: new windows go to the grid's true end.
    public var atEnd: Bool

    public init(returns: [Return] = [], added: [WindowID] = [], anchor: WindowID?, atEnd: Bool) {
        self.returns = returns
        self.added = added
        self.anchor = anchor
        self.atEnd = atEnd
    }

    /// Places the windows of `eligible` (the windows the arrangement tiles, in its order) that `layout` lacks: returning windows by their homes,
    /// then the new ones, then any other as a new window. A window outside `eligible` takes no place, and a returning one counts as still away.
    public func place(into layout: Layout, eligible: [WindowID], room: GridRoom) -> Layout {
        let tiled = Set(eligible)
        var layout = layout
        for group in returns {
            let ids = group.ids.filter { tiled.contains($0) && !layout.windowIDs.contains($0) }
            guard !ids.isEmpty else { continue }
            let away = group.away.union(group.ids).subtracting(ids).subtracting(layout.windowIDs)
            layout = layout.returning(ids, home: away.isEmpty ? group.home : group.home.removing(away), room: room, grid: true)
        }
        var anchor = atEnd ? nil : anchor.flatMap { layout.windowIDs.contains($0) ? $0 : nil }
        for id in added + eligible where tiled.contains(id) && !layout.windowIDs.contains(id) {
            layout = layout.gridAdding(id, beside: anchor, atEnd: atEnd, room: room)
            if !atEnd { anchor = id }
        }
        return layout
    }
}

/// An automatic `max-columns` grid changes only where windows join or leave: the other rows stay as they are, and nothing is wrapped again.
extension Layout {
    /// Adds a new window to the grid. With `atEnd`, at the true end of the layout: the end of the bottom row when it has room, else a new row at
    /// the bottom. Otherwise beside `anchor` in its row when that row has room, else at the end of the row with the fewest windows among those
    /// with room (the lower row on a tie), else in a new row on top. A layout that is not rows of windows takes it as `inserting` does.
    public func gridAdding(_ id: WindowID, beside anchor: WindowID?, atEnd: Bool, room: GridRoom) -> Layout {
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

    /// Removes windows from the grid: each leaves its row, whose other windows keep their shares among themselves, and an emptied row goes.
    /// When exactly one window leaves a row of two or more and another row holds a single window, that window (the topmost such one) takes the
    /// leaving window's slot and share instead, and its row goes, provided the result fits `room`. Without `room`, windows are only removed.
    public func gridRemoving(_ gone: Set<WindowID>, room: GridRoom?) -> Layout {
        let pruned = removing(gone)
        guard let room, let moved = gridCompacted(gone), room.fits(moved) else { return pruned }
        return moved
    }

    /// This grid with the shares its windows have in `current`, so an edit made since stays, however small: a row `current` holds as it is
    /// takes its shares; a row `current` holds less windows that left keeps the share those had here, and the others divide the rest as they do
    /// now. The rows' shares too when every row of `current` is the row here less windows that left. The layout itself when nothing differs
    /// beyond floating-point noise.
    func keepingShares(of current: Layout) -> Layout {
        guard var grid = GridShape(self), let now = current.gridRows else { return normalized() }
        var changed = false
        for (i, members) in grid.rows.enumerated() {
            if let j = now.rows.firstIndex(of: members) {
                if now.rowRatios[j] != grid.rowRatios[i] { grid.rowRatios[i] = now.rowRatios[j]; changed = true }
                continue
            }
            // The same windows in the same order, less those that left.
            guard let j = now.rows.firstIndex(where: { !$0.isEmpty && members.filter(Set($0).contains) == $0 }) else { continue }
            let stayed = members.indices.filter { now.rows[j].contains(members[$0]) }
            let total = stayed.map { grid.rowRatios[i][$0] }.reduce(0, +)
            let sum = now.rowRatios[j].reduce(0, +)
            guard total > 0, sum > 0 else { continue }
            for (k, index) in stayed.enumerated() {
                let share = total * now.rowRatios[j][k] / sum
                if abs(share - grid.rowRatios[i][index]) > 1e-9 { grid.rowRatios[i][index] = share; changed = true }
            }
        }
        if now.rows.count == grid.rows.count, zip(now.rows, grid.rows).allSatisfy({ Set($0).isSubset(of: Set($1)) }), now.columnRatios != grid.columnRatios {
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
    /// has room, into a row of its own where it was alone (above the row now holding the windows that were below it), else as a new window joins
    /// (`gridAdding`). A home of another kind (a custom layout) only gives the window back; it joins as a new window does.
    func gridReturning(_ id: WindowID, home: Layout, room: GridRoom) -> Layout {
        if windowIDs.contains(id) { return self }
        guard home.automaticShape == automaticShape, let grid = GridShape(self), let homeRows = home.gridRows?.rows,
              let homeRow = homeRows.firstIndex(where: { $0.contains(id) }) else {
            return gridAdding(id, beside: nil, atEnd: false, room: room)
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
        return gridAdding(id, beside: nil, atEnd: false, room: room)
    }
}

/// A grid as rows of windows with their shares, rebuilt into a layout with the original's mark and short heights.
private struct GridShape {
    var rows: [[WindowID]]
    var rowRatios: [[Double]]
    var columnRatios: [Double]
    var heights: [WindowID: Double]
    let automaticShape: Bool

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
