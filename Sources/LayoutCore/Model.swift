import CoreGraphics
import Foundation

/// Window identifier: the CGWindowID itself.
public struct WindowID: Hashable, Codable, Comparable, CustomStringConvertible {
    public let raw: UInt32
    public init(_ raw: UInt32) { self.raw = raw }
    public static func < (a: WindowID, b: WindowID) -> Bool { a.raw < b.raw }
    public var description: String { "w\(raw)" }
}

public enum Axis: String, Codable {
    case horizontal
    case vertical
}

/// Knowledge of size constraints. "Unknown" is not "no minimum size".
public enum SizeKnowledge: Equatable, Codable {
    /// A value obtained from the OS or app.
    case known(CGSize)
    /// Inferred from measurements; invalidated by expiry or contradiction.
    case estimated(CGSize)
    case unknown

    public var size: CGSize? {
        switch self {
        case .known(let s), .estimated(let s): return s
        case .unknown: return nil
        }
    }

    /// Combines two pieces of knowledge: known > estimated > unknown; the same kind takes the larger value per axis.
    public func merged(with other: SizeKnowledge) -> SizeKnowledge {
        switch (self, other) {
        case (.unknown, _): return other
        case (_, .unknown): return self
        case (.known(let a), .known(let b)): return .known(CGSize(width: max(a.width, b.width), height: max(a.height, b.height)))
        case (.known, .estimated): return self
        case (.estimated, .known): return other
        case (.estimated(let a), .estimated(let b)): return .estimated(CGSize(width: max(a.width, b.width), height: max(a.height, b.height)))
        }
    }
}

/// Layout intent: split structure and ratios, without positions or sizes.
/// An accordion has the same children and ratios, but the focused window takes most of the frame instead of following the ratios.
public indirect enum LayoutNode: Equatable, Codable {
    case leaf(WindowID)
    case split(Axis, children: [LayoutNode], ratios: [Double])
    case accordion(Axis, children: [LayoutNode], ratios: [Double])

    /// Contents shared by tile splits and accordions; nil for a leaf.
    public var box: (axis: Axis, children: [LayoutNode], ratios: [Double], accordion: Bool)? {
        switch self {
        case .leaf: return nil
        case .split(let axis, let children, let ratios): return (axis, children, ratios, false)
        case .accordion(let axis, let children, let ratios): return (axis, children, ratios, true)
        }
    }

    public static func container(axis: Axis, children: [LayoutNode], ratios: [Double], accordion: Bool) -> LayoutNode {
        accordion
            ? .accordion(axis, children: children, ratios: ratios)
            : .split(axis, children: children, ratios: ratios)
    }

    public var windowIDs: [WindowID] {
        switch self {
        case .leaf(let id): return [id]
        case .split(_, let children, _), .accordion(_, let children, _): return children.flatMap { $0.windowIDs }
        }
    }

    /// There is an accordion split containing id.
    public func containsAccordion(around id: WindowID? = nil) -> Bool {
        switch self {
        case .leaf:
            return false
        case .split(_, let children, _):
            return children.contains { $0.containsAccordion(around: id) }
        case .accordion(_, let children, _):
            guard let id else { return true }
            if windowIDs.contains(id) { return true }
            return children.contains { $0.containsAccordion(around: id) }
        }
    }

    public var leafCount: Int { windowIDs.count }

    private enum CodingKeys: String, CodingKey { case kind, id, axis, children, ratios }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        if kind == "leaf" {
            self = .leaf(try c.decode(WindowID.self, forKey: .id))
        } else {
            let axis = try c.decode(Axis.self, forKey: .axis)
            let children = try c.decode([LayoutNode].self, forKey: .children)
            guard !children.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .children, in: c, debugDescription: "A container needs at least one child.")
            }
            let ratios = Self.repairedRatios(try c.decode([Double].self, forKey: .ratios), count: children.count)
            self = kind == "accordion"
                ? .accordion(axis, children: children, ratios: ratios)
                : .split(axis, children: children, ratios: ratios)
        }
    }

    /// Resets saved ratios to equal shares when they do not match the child count or are not positive and finite, so out-of-range reads never crash.
    static func repairedRatios(_ ratios: [Double], count: Int) -> [Double] {
        if ratios.count == count, ratios.allSatisfy({ $0.isFinite && $0 > 0 }) { return ratios }
        return Array(repeating: 1 / Double(count), count: count)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let id):
            try c.encode("leaf", forKey: .kind)
            try c.encode(id, forKey: .id)
        case .split(let axis, let children, let ratios):
            try c.encode("split", forKey: .kind)
            try c.encode(axis, forKey: .axis)
            try c.encode(children, forKey: .children)
            try c.encode(ratios, forKey: .ratios)
        case .accordion(let axis, let children, let ratios):
            try c.encode("accordion", forKey: .kind)
            try c.encode(axis, forKey: .axis)
            try c.encode(children, forKey: .children)
            try c.encode(ratios, forKey: .ratios)
        }
    }
}

public struct Layout: Equatable, Codable {
    public var root: LayoutNode?
    /// Heights of leaves that did not fill their column, keeping short leaves that horizontal ratios cannot express for the next calculation.
    public var leftoverHeights: [WindowID: Double]
    /// LazySpace chose this structure (the first layout, or `max-columns` rows) and no structural edit has changed it since, so `max-columns`
    /// may wrap it again when windows join or leave. Edits that keep the structure keep it; join, split, accordion, and moves clear it.
    /// Saved only when true: a state file without it holds a custom layout.
    public var automaticShape: Bool
    public init(root: LayoutNode?, leftoverHeights: [WindowID: Double] = [:], automaticShape: Bool = false) {
        self.root = root
        self.leftoverHeights = leftoverHeights.filter { $0.value > 0 }
        self.automaticShape = automaticShape
    }
    public var windowIDs: [WindowID] { root?.windowIDs ?? [] }

    public func containsAccordion(around id: WindowID? = nil) -> Bool {
        root?.containsAccordion(around: id) ?? false
    }

    private enum CodingKeys: String, CodingKey { case root, leftoverHeights, automaticShape }

    private struct HeightEntry: Codable {
        var id: WindowID
        var height: Double
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        root = try c.decodeIfPresent(LayoutNode.self, forKey: .root)
        let entries = try c.decodeIfPresent([HeightEntry].self, forKey: .leftoverHeights) ?? []
        // Saved state with duplicate IDs does not crash; the first value wins.
        leftoverHeights = Dictionary(entries.map { ($0.id, $0.height) }, uniquingKeysWith: { first, _ in first })
            .filter { $0.value.isFinite && $0.value > 0 }
        automaticShape = try c.decodeIfPresent(Bool.self, forKey: .automaticShape) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(root, forKey: .root)
        if !leftoverHeights.isEmpty {
            try c.encode(leftoverHeights.map { HeightEntry(id: $0.key, height: $0.value) }.sorted { $0.id < $1.id }, forKey: .leftoverHeights)
        }
        if automaticShape { try c.encode(true, forKey: .automaticShape) }
    }

    /// The same layout with the mark set or cleared.
    public func marked(automaticShape: Bool) -> Layout {
        var copy = self
        copy.automaticShape = automaticShape
        return copy
    }

    /// The windows of each row, top to bottom, and the shares, when the layout is rows of windows: one window, one row of windows side by side,
    /// or a column of such rows. nil for anything else (a nested column, an accordion).
    public var gridRows: (rows: [[WindowID]], rowRatios: [[Double]], columnRatios: [Double])? {
        func row(_ node: LayoutNode) -> ([WindowID], [Double])? {
            switch node {
            case .leaf(let id): return ([id], [1])
            case .split(.horizontal, let children, let ratios):
                let ids = children.compactMap { child -> WindowID? in if case .leaf(let id) = child { return id } else { return nil } }
                return ids.count == children.count ? (ids, ratios) : nil
            default: return nil
            }
        }
        guard let root else { return nil }
        if let single = row(root) { return ([single.0], [single.1], [1]) }
        guard case .split(.vertical, let children, let ratios) = root else { return nil }
        let rows = children.compactMap(row)
        guard rows.count == children.count else { return nil }
        return (rows.map(\.0), rows.map(\.1), ratios)
    }

    public func replacingRoot(_ newRoot: LayoutNode?) -> Layout {
        Layout(root: newRoot, leftoverHeights: leftoverHeights, automaticShape: automaticShape)
    }

    /// Replaces a leaf's ID; used when a tab switch swaps windows in the same frame.
    public func replacing(_ id: WindowID, with newID: WindowID) -> Layout {
        guard let root, windowIDs.contains(id) else { return self }
        func go(_ node: LayoutNode) -> LayoutNode {
            switch node {
            case .leaf(let leaf): return .leaf(leaf == id ? newID : leaf)
            case .split(let axis, let children, let ratios): return .split(axis, children: children.map(go), ratios: ratios)
            case .accordion(let axis, let children, let ratios): return .accordion(axis, children: children.map(go), ratios: ratios)
            }
        }
        var heights = leftoverHeights
        if let height = heights.removeValue(forKey: id) { heights[newID] = height }
        return Layout(root: go(root), leftoverHeights: heights, automaticShape: automaticShape)
    }

    /// Collapses single-child splits and merges nested splits of the parent's direction in place.
    /// Ratios are multiplied by the parent's share, so frames do not change; remaining nested splits run opposite to their parent.
    public func normalized() -> Layout {
        Layout(root: root.map(Layout.flattenSameAxis), leftoverHeights: leftoverHeights, automaticShape: automaticShape)
    }

    private static func flattenSameAxis(_ node: LayoutNode) -> LayoutNode {
        guard let box = node.box else { return node }
        var flatChildren: [LayoutNode] = []
        var flatRatios: [Double] = []
        for (child, ratio) in zip(box.children, box.ratios) {
            let flat = flattenSameAxis(child)
            // Merging an accordion into a tile parent would lose its strip order; an accordion parent does absorb same-direction tiles.
            if let nested = flat.box, nested.axis == box.axis, box.accordion || !nested.accordion {
                for (nestedChild, nestedRatio) in zip(nested.children, nested.ratios) {
                    flatChildren.append(nestedChild)
                    flatRatios.append(ratio * nestedRatio)
                }
            } else {
                flatChildren.append(flat)
                flatRatios.append(ratio)
            }
        }
        if flatChildren.count == 1 { return flatChildren[0] }
        let total = flatRatios.reduce(0, +)
        let scaled = total > 0
            ? flatRatios.map { $0 / total }
            : Array(repeating: 1 / Double(flatChildren.count), count: flatChildren.count)
        return LayoutNode.container(axis: box.axis, children: flatChildren, ratios: scaled, accordion: box.accordion)
    }

    /// Removes vanished windows from the layout intent, collapsing single-child splits.
    /// When a leaf other than the first of a vertical split remains, its short height is dropped so it fills the column.
    public func removing(_ gone: Set<WindowID>, keepHeights: Set<WindowID> = []) -> Layout {
        let promoted = root.map { Layout.guestsPromoted(byPruning: $0, gone: gone) } ?? []
        var heights = leftoverHeights
        for id in gone.union(promoted) where !keepHeights.contains(id) { heights[id] = nil }
        let layout = Layout(root: root.flatMap { Layout.prune($0, gone: gone) }, leftoverHeights: heights, automaticShape: automaticShape).normalized()
        // A single remaining window does not inherit the column's short height. Heights of removed windows are kept for restoring.
        if layout.windowIDs.count <= 1 {
            var kept = layout.leftoverHeights
            for id in layout.windowIDs { kept[id] = nil }
            return Layout(root: layout.root, leftoverHeights: kept, automaticShape: automaticShape)
        }
        return layout
    }

    /// Unused height below a leaf: among leaves meeting need in width and height, the one with the largest area.
    public struct UnusedStackHost: Equatable {
        public var id: WindowID
        public var usedHeight: Double
        public var unusedHeight: Double
        public init(id: WindowID, usedHeight: Double, unusedHeight: Double) {
            self.id = id
            self.usedHeight = usedHeight
            self.unusedHeight = unusedHeight
        }
    }

    /// Call it on the plan's shape: a window in an accordion (folded or not) never hosts, since its siblings can cover the space below it.
    public func unusedStackHost(rects: [WindowID: CGRect], area: CGRect, need: CGSize, tolerance: CGFloat = 1) -> UnusedStackHost? {
        var best: UnusedStackHost?
        var bestArea = 0.0
        let overlapping = accordionMembers
        for id in windowIDs where !overlapping.contains(id) {
            guard let frame = rects[id] else { continue }
            var bottom = area.maxY
            for otherID in windowIDs where otherID != id {
                guard let other = rects[otherID] else { continue }
                let overlapX = other.minX < frame.maxX - tolerance && other.maxX > frame.minX + tolerance
                if overlapX, other.minY >= frame.maxY - tolerance {
                    bottom = min(bottom, other.minY)
                }
            }
            let unused = bottom - frame.maxY
            guard frame.width + tolerance >= need.width, unused + tolerance >= need.height else { continue }
            let score = unused * frame.width
            if score > bestArea {
                bestArea = score
                best = UnusedStackHost(id: id, usedHeight: frame.height, unusedHeight: unused)
            }
        }
        return best
    }

    /// Adds a new window while keeping the existing structure.
    /// - Empty: a leaf. A leaf: a horizontal split. A horizontal split: appended, weighted at the siblings' average.
    /// - A vertical split (stacked rows): added to the row with the fewest leaves (the last one on a tie).
    public func inserting(_ id: WindowID) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let root else { return replacingRoot(.leaf(id)) }
        return replacingRoot(Layout.insert(id, into: root)).normalized()
    }

    /// Adds a new window right after the last window in the order (the grid the explicit arrangement builds from the order then ends with it),
    /// not to the row with the fewest leaves.
    public func appending(_ id: WindowID) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let last = windowIDs.last else { return inserting(id) }
        return inserting(id, beside: last, after: true)
    }

    /// Stacks into the unused space below the given leaf, with ratios of its current height to the space. Other leaves' frames stay.
    public func inserting(_ id: WindowID, stackingBelow target: WindowID, hostHeight: Double, unusedHeight: Double) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let root, windowIDs.contains(target) else { return inserting(id) }
        let total = hostHeight + unusedHeight
        let ratios = total > 0 ? [hostHeight / total, unusedHeight / total] : [0.5, 0.5]
        var next = replacingRoot(Layout.replaceLeaf(root, target: target, with: .split(.vertical, children: [.leaf(target), .leaf(id)], ratios: ratios)))
        if next.leftoverHeights[target] == nil, hostHeight > 0 {
            next.leftoverHeights[target] = hostHeight
        }
        return next.normalized()
    }

    /// Adds a new window sharing the given leaf's place (other leaves' frames stay).
    /// The split is horizontal if the leaf's frame is wider than tall, vertical otherwise.
    public func inserting(_ id: WindowID, splitting target: WindowID, targetRect: CGRect) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let root, windowIDs.contains(target) else { return inserting(id) }
        let axis: Axis = targetRect.width >= targetRect.height ? .horizontal : .vertical
        return replacingRoot(Layout.replaceLeaf(root, target: target, with: .split(axis, children: [.leaf(target), .leaf(id)], ratios: [0.5, 0.5]))).normalized()
    }

    /// Adds a new window as the next sibling of the given leaf (i3 / AeroSpace "open next to the focused window").
    /// Its weight is the siblings' average, so an even row shrinks evenly after normalizing.
    /// A root leaf becomes a horizontal split; without the leaf, the window is appended.
    public func inserting(_ id: WindowID, beside target: WindowID, after: Bool = true) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let root, windowIDs.contains(target) else { return inserting(id) }
        if case .leaf = root {
            let pair: [LayoutNode] = after ? [root, .leaf(id)] : [.leaf(id), root]
            return replacingRoot(.split(.horizontal, children: pair, ratios: [0.5, 0.5])).normalized()
        }
        return replacingRoot(Layout.insertSibling(id, beside: target, after: after, in: root)).normalized()
    }

    /// Returns a window from floating. If the remaining order is unchanged since it floated, uses the tree from before;
    /// otherwise puts it back into the current tree, outside the group it was beside.
    /// Windows that left the same home together come back as that home when the rest of the layout still matches it;
    /// otherwise they return one at a time (a stack of three cannot be rebuilt from its parts one by one).
    /// `room` (an automatic `max-columns` grid) takes an automatic home back whole only when it has room for it, keeping the shares of rows that
    /// did not change meanwhile (`keepingShares`), and otherwise puts a window where the grid has room (`gridReturning`).
    /// `grid` (`max-columns` is set) takes `home` back whole only with the same intent (`sameIntent(as:)`), and also when the current layout is
    /// `home` without the windows removed with a single window moved into the slot (`gridCompacted`), or, with `room`, wrapped again after its
    /// last window left (`gridTailRemoved`).
    public func returning(_ ids: [WindowID], home: Layout, room: GridRoom? = nil, grid: Bool = false) -> Layout {
        placementReturning(ids, home: home, room: room, grid: grid).layout
    }

    public func returning(_ id: WindowID, home: Layout, room: GridRoom? = nil, grid: Bool = false) -> Layout {
        returning([id], home: home, room: room, grid: grid)
    }

    /// Report the actual choice. Returning beside a neighbor can produce the same rows as appending, but only an append
    /// should reconsider the column count beside the dialog region.
    func placementReturning(_ ids: [WindowID], home: Layout, room: GridRoom?, grid: Bool) -> (layout: Layout, wrapped: Bool) {
        let missing = Set(ids)
        let back = restoredHome(home, without: missing, room: room, grid: grid)
        if let back, !home.automaticShape || room?.fits(back) != false { return (back, false) }

        var next = self
        var wrapped = false
        if ids.count > 1 {
            for id in ids {
                let placement = next.placementReturning([id], home: home, room: room, grid: grid)
                next = placement.layout
                wrapped = wrapped || placement.wrapped
            }
        } else if let id = ids.first {
            if let room {
                if let nearby = gridReturning(id, home: home, room: room) {
                    next = nearby
                } else {
                    next = gridAppending([id], room: room)
                    wrapped = automaticShape
                }
            } else {
                next = home.returnAnchor(for: id).map { inserting(id, at: $0) } ?? inserting(id)
            }
            if next.leftoverHeights[id] == nil, let height = home.leftoverHeights[id], height > 0 {
                next.leftoverHeights[id] = height
            }
            next = next.normalized()
        }
        // Keep the original home if even a different placement has no room.
        if let back, let room, !room.fits(next) { return (back, false) }
        return (next, wrapped)
    }

    /// Try the home with the changes made while the windows were away. After a tail removal, compare row membership
    /// independently of resized splits and use the same wrap to identify edits to the shares.
    private func restoredHome(_ home: Layout, without ids: Set<WindowID>, room: GridRoom?, grid: Bool) -> Layout? {
        guard ids.isSubset(of: Set(home.windowIDs)), !grid || sameIntent(as: home) else { return nil }
        // The configured column limit may have changed while the window was away. Reconstruct the
        // wrap from the surviving rows, then judge the restored home in today's available space.
        if grid, home.automaticShape, let room, ids.count == 1, let last = home.windowIDs.last, ids.contains(last),
           let rows = gridRows?.rows, let columns = rows.map(\.count).max() {
            let rest = Array(home.windowIDs.dropLast())
            if rows == Planner.gridRows(rest, columns: columns) {
                let wrapped = home.gridWrapped(rest, columns: columns, room: room)
                return home.keepingShares(of: self, since: room.savedLayout(wrapped))
            }
        }
        // A capped window may have given its unused width to a neighbor while the others were away.
        func restored(matching candidate: Layout) -> Layout? {
            if let room, home.automaticShape {
                let packed = room.savedLayout(candidate)
                if Layout.sameShape(root, packed.root) { return home.keepingShares(of: self, since: packed) }
            }
            guard Layout.sameShape(root, candidate.root) else { return nil }
            return room != nil && home.automaticShape ? home.keepingShares(of: self) : home.normalized()
        }
        if let back = restored(matching: home.removing(ids, keepHeights: ids)) { return back }
        guard grid, home.automaticShape, let moved = home.gridCompacted(ids, keepHeights: ids) else { return nil }
        return restored(matching: moved)
    }

    /// Whether `home` can be taken back whole: LazySpace made both structures or neither (`automaticShape`). When that changed since (an
    /// explicit arrangement rebuilt the grid, an edit replaced it), the current layout is kept and `home` only tells where the window returns.
    /// An emptied layout has nothing to tell.
    private func sameIntent(as home: Layout) -> Bool { root == nil || home.automaticShape == automaticShape }

    /// Inserts a new window where the floated window would return; appended if its neighbors are gone.
    public func inserting(_ id: WindowID, inPlaceOf floated: WindowID, home: Layout) -> Layout {
        guard home.windowIDs.contains(floated), let anchor = home.returnAnchor(for: floated) else { return inserting(id) }
        return inserting(id, at: anchor)
    }

    private func inserting(_ id: WindowID, at anchor: ReturnAnchor) -> Layout {
        let present = Set(anchor.sibling.windowIDs).intersection(Set(windowIDs))
        guard let group = Layout.findExact(root, ids: present) else { return inserting(id) }
        if case .leaf(let target) = group {
            return inserting(id, beside: target, after: anchor.after).normalized()
        }
        return insertingBesideGroup(id, group: group, after: anchor.after, axis: anchor.axis).normalized()
    }

    private struct ReturnAnchor {
        var sibling: LayoutNode
        var after: Bool
        var axis: Axis
    }

    private func returnAnchor(for id: WindowID) -> ReturnAnchor? {
        guard let root, let path = LayoutEdit.pathTo(id, in: root), let index = path.last else { return nil }
        guard let box = LayoutEdit.node(at: Array(path.dropLast()), in: root).box else { return nil }
        let axis = box.axis
        let children = box.children
        if index > 0 {
            return ReturnAnchor(sibling: children[index - 1], after: true, axis: axis)
        }
        if index + 1 < children.count {
            return ReturnAnchor(sibling: children[index + 1], after: false, axis: axis)
        }
        return nil
    }

    /// If the neighbor is a split, places the window beside the whole split, not inside it. If the group is the current root, wraps it in the orientation from when the window floated.
    private func insertingBesideGroup(_ id: WindowID, group: LayoutNode, after: Bool, axis: Axis) -> Layout {
        if windowIDs.contains(id) { return self }
        guard let root else { return inserting(id) }
        if root == group {
            let pair: [LayoutNode] = after ? [root, .leaf(id)] : [.leaf(id), root]
            return replacingRoot(.split(axis, children: pair, ratios: [0.5, 0.5]))
        }
        guard let replaced = Layout.insertBeside(id, target: group, after: after, in: root) else {
            return inserting(id)
        }
        return replacingRoot(replaced)
    }

    private static func findExact(_ node: LayoutNode?, ids: Set<WindowID>) -> LayoutNode? {
        guard let node, !ids.isEmpty else { return nil }
        if Set(node.windowIDs) == ids { return node }
        if let box = node.box {
            for child in box.children {
                if let found = findExact(child, ids: ids) { return found }
            }
        }
        return nil
    }

    private static func insertBeside(_ id: WindowID, target: LayoutNode, after: Bool, in node: LayoutNode) -> LayoutNode? {
        guard let box = node.box else { return nil }
        if let index = box.children.firstIndex(of: target) {
            var newChildren = box.children
            let insertAt = after ? index + 1 : index
            newChildren.insert(.leaf(id), at: insertAt)
            return LayoutNode.container(axis: box.axis, children: newChildren, ratios: ratiosAdmitting(box.ratios, at: insertAt), accordion: box.accordion)
        }
        for (i, child) in box.children.enumerated() {
            if let updated = insertBeside(id, target: target, after: after, in: child) {
                var copy = box.children
                copy[i] = updated
                return LayoutNode.container(axis: box.axis, children: copy, ratios: box.ratios, accordion: box.accordion)
            }
        }
        return nil
    }

    private static func sameShape(_ lhs: LayoutNode?, _ rhs: LayoutNode?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (.leaf(let a), .leaf(let b)):
            return a == b
        case (.split(let axis, let children, let ratios), .split(let otherAxis, let otherChildren, let otherRatios)),
             (.accordion(let axis, let children, let ratios), .accordion(let otherAxis, let otherChildren, let otherRatios)):
            guard axis == otherAxis, children.count == otherChildren.count, ratios.count == otherRatios.count else { return false }
            for (ratio, other) in zip(ratios, otherRatios) where abs(ratio - other) > 0.02 { return false }
            return zip(children, otherChildren).allSatisfy { sameShape($0, $1) }
        default:
            return false
        }
    }

    private static func insertSibling(_ id: WindowID, beside target: WindowID, after: Bool, in node: LayoutNode) -> LayoutNode {
        guard let box = node.box else { return node }
        if let index = box.children.firstIndex(where: { if case .leaf(let l) = $0 { return l == target } else { return false } }) {
            var newChildren = box.children
            let insertAt = after ? index + 1 : index
            newChildren.insert(.leaf(id), at: insertAt)
            return LayoutNode.container(axis: box.axis, children: newChildren, ratios: ratiosAdmitting(box.ratios, at: insertAt), accordion: box.accordion)
        }
        return LayoutNode.container(axis: box.axis, children: box.children.map { insertSibling(id, beside: target, after: after, in: $0) }, ratios: box.ratios, accordion: box.accordion)
    }

    /// Writes split ratios back from actual frames, so a distribution shrunk by caps becomes the intent for the next calculation.
    /// Only leaves with space below them in their column keep a height in leftoverHeights; leaves reaching the bottom are just split vertically.
    /// `shape` is the plan's tree as placed, node for node with this one: a split shown as an accordion (folded) keeps its ratios, as an accordion does.
    /// A split whose ratios already give its frames keeps them. `limits` are the constraints and options the frames are judged with: with them,
    /// the children's minimums count too, so a window held at its minimum does not become the intent. Without them, only ratios that give the frames
    /// with no minimum stay. `tolerance` is how far a frame read back from the screen may be from the length the ratios give (0 for a plan's own tiles).
    public func packing(rects: [WindowID: CGRect], shape: Layout, limits: (constraints: [WindowID: SizeKnowledge], options: PlannerOptions)? = nil,
                        tolerance: Double = 0) -> Layout {
        var heights = leftoverHeights
        let bottom = rects.values.map(\.maxY).max() ?? 0
        let accordionIDs = shape.accordionMembers
        for id in windowIDs where !accordionIDs.contains(id) {
            guard let frame = rects[id] else { continue }
            let hasBelow = windowIDs.contains { other in
                guard other != id, let otherFrame = rects[other] else { return false }
                let overlapX = otherFrame.minX < frame.maxX - 1 && otherFrame.maxX > frame.minX + 1
                return overlapX && otherFrame.minY >= frame.maxY - 1
            }
            if hasBelow { continue }
            if bottom - frame.maxY > 1 {
                heights[id] = frame.height
            } else {
                heights[id] = nil
            }
        }
        return Layout(root: root.map { Layout.pack($0, shape: shape.root, rects: rects, limits: limits, tolerance: tolerance) }, leftoverHeights: heights,
                      automaticShape: automaticShape)
    }

    /// Where a share edit of `id` starts, and whether the splits it moves tile by their ratios. The split it moves along each of `axes` is the nearest
    /// split along that axis holding `id` and another window, as `LayoutEdit.resize` finds it. It takes the ratios of its tiles, for all of its
    /// children, so the edit moves a boundary from where it is shown: with `limits`, where size limits hold the tiles away from its ratios
    /// (a plan's own tiles); without, wherever its ratios do not give the tiles within `tolerance` (frames a drag was measured from). Every other split
    /// keeps its ratios. `tiled` is false when such a split is an accordion or shown as one (folded), whose tiles do not follow its ratios.
    public func shareEditStart(editing id: WindowID, along axes: [Axis], rects: [WindowID: CGRect], shape: Layout,
                               limits: (constraints: [WindowID: SizeKnowledge], options: PlannerOptions)?, maximums: [WindowID: CGSize] = [:],
                               tolerance: Double = 0) -> (layout: Layout, tiled: Bool) {
        guard let root, let path = LayoutEdit.pathTo(id, in: root) else { return (self, false) }
        var nodes = [root]
        for index in path { if let children = nodes.last?.box?.children { nodes.append(children[index]) } }
        let targets = Set(axes.compactMap { axis in
            stride(from: path.count - 1, through: 0, by: -1).first { depth in
                guard let box = nodes[depth].box else { return false }
                return box.axis == axis && box.children.count >= 2
            }.map { Array(path.prefix($0)) }
        })
        var tiled = !targets.isEmpty
        func show(_ node: LayoutNode, shape: LayoutNode?, at path: [Int]) -> LayoutNode {
            guard let box = node.box else { return node }
            let shapes = shape?.box?.children
            let inner = box.children.enumerated().map { index, child in
                show(child, shape: shapes.flatMap { $0.count == box.children.count ? $0[index] : nil }, at: path + [index])
            }
            let same = LayoutNode.container(axis: box.axis, children: inner, ratios: box.ratios, accordion: box.accordion)
            guard targets.contains(path) else { return same }
            // An accordion, or a split shown as one (folded), does not tile by its ratios.
            guard case .split(let axis, let children, let ratios) = node, !(shape?.box?.accordion == true && shape?.windowIDs == node.windowIDs) else {
                tiled = false
                return same
            }
            guard let reading = Layout.reading(children, ratios: ratios, along: axis, rects: rects, limits: limits,
                                               maximums: maximums, tolerance: tolerance),
                  !reading.given else { return same }
            // Editing a short window itself discards its temporary height and uses its intended share. A short
            // neighbor must not hide the real boundary of the window being edited when other limits also bind.
            if limits != nil, axis == .vertical, leftoverHeights[id] != nil, !reading.held { return same }
            return .split(axis, children: inner, ratios: reading.tiles)
        }
        return (Layout(root: show(root, shape: shape.root, at: []), leftoverHeights: leftoverHeights, automaticShape: automaticShape), tiled)
    }

    /// Windows inside an accordion. Remembering accordion overlap as free height would make the next calculation shrink the strips further.
    public var accordionMembers: Set<WindowID> { root.map(Layout.accordionMembers) ?? [] }

    private static func accordionMembers(_ node: LayoutNode) -> Set<WindowID> {
        switch node {
        case .leaf:
            return []
        case .split(_, let children, _):
            return children.reduce(into: Set<WindowID>()) { $0.formUnion(accordionMembers($1)) }
        case .accordion:
            return Set(node.windowIDs)
        }
    }

    /// `shape` is the same node as placed; nil or a different structure counts as tiled as written.
    private static func pack(_ node: LayoutNode, shape: LayoutNode?, rects: [WindowID: CGRect], limits: (constraints: [WindowID: SizeKnowledge], options: PlannerOptions)?,
                             tolerance: Double) -> LayoutNode {
        let shapes = shape?.box?.children
        func shapeOf(_ index: Int) -> LayoutNode? {
            guard let shapes, shapes.indices.contains(index), shapes.count == node.box?.children.count else { return nil }
            return shapes[index]
        }
        switch node {
        case .leaf:
            return node
        case .accordion(let axis, let children, let ratios):
            return .accordion(axis, children: children.enumerated().map { pack($1, shape: shapeOf($0), rects: rects, limits: limits, tolerance: tolerance) }, ratios: ratios)
        case .split(let axis, let children, let ratios):
            let packed = children.enumerated().map { pack($1, shape: shapeOf($0), rects: rects, limits: limits, tolerance: tolerance) }
            // Shown as an accordion: its frames overlap and say nothing about the ratios.
            if shape?.box?.accordion == true, shape?.windowIDs == node.windowIDs {
                return .split(axis, children: packed, ratios: ratios)
            }
            guard let reading = reading(children, ratios: ratios, along: axis, rects: rects, limits: limits, tolerance: tolerance) else {
                return .split(axis, children: packed, ratios: ratios)
            }
            return .split(axis, children: packed, ratios: reading.given || reading.held ? ratios : reading.tiles)
        }
    }

    /// How a split's ratios relate to its frames: `given` when they give these lengths with no minimum, `held` when they do only with the
    /// children's known minimums and any supplied maximums. Share edits include learned caps but omit temporary leftover heights.
    /// Returns nil when a child has no frame or the frames have no length.
    /// Read back from whole-point lengths, ratios lean toward the last child, more with every change of work-area size and back, and a window
    /// held at its minimum on a smaller area would keep the others from their shares on a larger one; so a split that is given or held keeps its ratios.
    private static func reading(_ children: [LayoutNode], ratios: [Double], along axis: Axis, rects: [WindowID: CGRect],
                                limits: (constraints: [WindowID: SizeKnowledge], options: PlannerOptions)?, maximums: [WindowID: CGSize] = [:],
                                tolerance: Double = 0) -> (given: Bool, held: Bool, tiles: [Double])? {
        guard children.allSatisfy({ child in child.windowIDs.contains { rects[$0] != nil } }) else { return nil }
        let lengths = children.map { span($0, along: axis, rects: rects) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return nil }
        let tiles = lengths.map { $0 / total }
        // Frames that leave a gap or overlap between children (a window resized on screen) do not show the ratios, whatever their lengths.
        if let limits, !adjoin(children, along: axis, gap: limits.options.innerGap(along: axis), rects: rects, tolerance: tolerance) {
            return (false, false, tiles)
        }
        func gives(_ distributed: [Double]?) -> Bool {
            guard let distributed, distributed.count == lengths.count else { return false }
            return zip(distributed, lengths).allSatisfy { abs($0 - $1) <= tolerance }
        }
        let given = gives(Planner.distribute(available: total, ratios: ratios, minimums: lengths.map { _ in 0 }))
        var assumed = Set<WindowID>()
        let held = !given && limits.map { limits in
            let minimums = children.map { child -> Double in
                let minimum = Planner.minimum(of: child, constraints: limits.constraints, options: limits.options, assumed: &assumed)
                return Double(axis == .horizontal ? minimum.width : minimum.height)
            }
            let caps = maximums.isEmpty ? nil : children.map {
                Planner.maximumLength(of: $0, along: axis, maximums: maximums, options: limits.options)
            }
            return gives(Planner.distribute(available: total, ratios: ratios, minimums: minimums, maximums: caps))
        } == true
        return (given, held, tiles)
    }

    /// Whether the children's frames follow one another along the axis, the inner gap apart.
    private static func adjoin(_ children: [LayoutNode], along axis: Axis, gap: Double, rects: [WindowID: CGRect], tolerance: Double) -> Bool {
        let extents = children.compactMap { child -> (start: Double, end: Double)? in
            let frames = child.windowIDs.compactMap { rects[$0] }
            guard !frames.isEmpty else { return nil }
            return axis == .horizontal ? (Double(frames.map(\.minX).min()!), Double(frames.map(\.maxX).max()!))
                : (Double(frames.map(\.minY).min()!), Double(frames.map(\.maxY).max()!))
        }.sorted { $0.start < $1.start }
        return zip(extents, extents.dropFirst()).allSatisfy { abs($1.start - $0.end - gap) <= tolerance }
    }

    private static func span(_ node: LayoutNode, along axis: Axis, rects: [WindowID: CGRect]) -> Double {
        let frames = node.windowIDs.compactMap { rects[$0] }
        guard let first = frames.first else { return 0 }
        switch axis {
        case .horizontal:
            return (frames.map(\.maxX).max() ?? first.maxX) - (frames.map(\.minX).min() ?? first.minX)
        case .vertical:
            return (frames.map(\.maxY).max() ?? first.maxY) - (frames.map(\.minY).min() ?? first.minY)
        }
    }

    /// Evens out every split's ratios, keeping the structure.
    /// Leaves in an evened vertical split drop their short heights; short leaves side by side keep them.
    public func balanced() -> Layout {
        func go(_ node: LayoutNode) -> LayoutNode {
            guard let box = node.box else { return node }
            return LayoutNode.container(axis: box.axis, children: box.children.map(go), ratios: Array(repeating: 1 / Double(box.children.count), count: box.children.count), accordion: box.accordion)
        }
        guard let root else { return self }
        let nextRoot = go(root)
        var heights = leftoverHeights
        func dropVertical(_ node: LayoutNode) {
            switch node {
            case .leaf:
                break
            case .split(let axis, let children, _), .accordion(let axis, let children, _):
                if axis == .vertical {
                    for id in node.windowIDs { heights[id] = nil }
                }
                for child in children { dropVertical(child) }
            }
        }
        dropVertical(nextRoot)
        return Layout(root: nextRoot, leftoverHeights: heights, automaticShape: automaticShape).normalized()
    }

    /// Axis of id's parent split; nil for a root leaf.
    public func parentAxis(of id: WindowID) -> Axis? {
        func go(_ node: LayoutNode) -> Axis? {
            guard let box = node.box else { return nil }
            for child in box.children {
                if case .leaf(let l) = child, l == id { return box.axis }
                if let found = go(child) { return found }
            }
            return nil
        }
        return root.flatMap(go)
    }

    private static func replaceLeaf(_ node: LayoutNode, target: WindowID, with replacement: LayoutNode) -> LayoutNode {
        switch node {
        case .leaf(let l): return l == target ? replacement : node
        case .split(let a, let c, let r): return .split(a, children: c.map { replaceLeaf($0, target: target, with: replacement) }, ratios: r)
        case .accordion(let a, let c, let r): return .accordion(a, children: c.map { replaceLeaf($0, target: target, with: replacement) }, ratios: r)
        }
    }

    /// A new sibling's weight is the existing siblings' average: with a sum of 1, the new window gets 1/(n+1) and the others n/(n+1).
    static func ratiosAdmitting(_ ratios: [Double], at index: Int) -> [Double] {
        guard !ratios.isEmpty else { return [1] }
        let average = ratios.reduce(0, +) / Double(ratios.count)
        var next = ratios
        let at = min(max(index, 0), next.count)
        next.insert(average, at: at)
        let total = next.reduce(0, +)
        guard total > 0 else {
            let share = 1 / Double(next.count)
            return Array(repeating: share, count: next.count)
        }
        return next.map { $0 / total }
    }

    private static func insert(_ id: WindowID, into node: LayoutNode) -> LayoutNode {
        guard let box = node.box else {
            return .split(.horizontal, children: [node, .leaf(id)], ratios: [0.5, 0.5])
        }
        // In an accordion or a horizontal row, a new window is appended as a sibling.
        if box.accordion || box.axis == .horizontal {
            return LayoutNode.container(axis: box.axis, children: box.children + [.leaf(id)], ratios: ratiosAdmitting(box.ratios, at: box.ratios.count), accordion: box.accordion)
        }
        var best = box.children.count - 1
        for (i, c) in box.children.enumerated() where c.leafCount < box.children[best].leafCount { best = i }
        var updated = box.children
        updated[best] = insert(id, into: box.children[best])
        return .split(.vertical, children: updated, ratios: box.ratios)
    }

    /// When the first child of a vertical split vanishes and the rest collapses, the rest was stacked into free space, so its short height is dropped.
    private static func guestsPromoted(byPruning node: LayoutNode, gone: Set<WindowID>) -> Set<WindowID> {
        guard let box = node.box else { return [] }
        let axis = box.axis
        let children = box.children
        var promoted = Set<WindowID>()
        let kept = children.compactMap { prune($0, gone: gone) }
        if axis == .vertical, kept.count == 1, let host = children.first, prune(host, gone: gone) == nil {
            promoted.formUnion(kept[0].windowIDs)
        }
        for child in children {
            promoted.formUnion(guestsPromoted(byPruning: child, gone: gone))
        }
        return promoted
    }

    private static func prune(_ node: LayoutNode, gone: Set<WindowID>) -> LayoutNode? {
        switch node {
        case .leaf(let id):
            return gone.contains(id) ? nil : node
        case .split(let axis, let children, let ratios), .accordion(let axis, let children, let ratios):
            let accordion = node.box?.accordion ?? false
            var keptChildren: [LayoutNode] = []
            var keptRatios: [Double] = []
            for (child, ratio) in zip(children, ratios) {
                if let kept = prune(child, gone: gone) {
                    keptChildren.append(kept)
                    keptRatios.append(ratio)
                }
            }
            if keptChildren.isEmpty { return nil }
            if keptChildren.count == 1 { return keptChildren[0] }
            let total = keptRatios.reduce(0, +)
            return LayoutNode.container(axis: axis, children: keptChildren, ratios: keptRatios.map { $0 / total }, accordion: accordion)
        }
    }
}
