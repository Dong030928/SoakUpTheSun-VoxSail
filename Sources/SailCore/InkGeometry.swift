import CoreGraphics
import Foundation

/// Measurements are in the same display points as PinDrawing.paint.
enum InkPen {
    static func width(compact: Bool = false) -> CGFloat { compact ? 3 : 3.9 }

    // A target's narrow side limits the correction. A long connector can
    // accommodate more drift than a short gap between adjacent controls.
    static func tolerance(extent: CGFloat, gap: CGFloat) -> CGFloat {
        guard extent > 0, gap > 0 else { return 0 }
        return min(extent / 3, gap / 2, sqrt(width() * min(extent,gap)))
    }
}

/// One immutable index per affected monitor and board revision. Arrows
/// query the local grid when choosing a target, then follow IDs directly.
struct InkTargetIndex {
    struct Target {
        let id: String
        let outline: InkOutline
        let decorative: Bool
        let reach: CGFloat
        var center: CGPoint { outline.center }
    }
    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }
    let bounds: CGRect
    private var widestReach: CGFloat = 0
    private let step: CGFloat
    private var cells: [Cell: UInt64] = [:]
    private var targets = [Target]()
    private var names = [String: Int]()

    init(monitor: Monitor, items: [OverlayItem], labels: [String: CGRect] = [:], canvas: CGRect? = nil) {
        bounds = canvas ?? CGRect(origin: .zero, size: monitor.bounds.size)
        let divisions = sqrt(CGFloat(max(1, items.count)) * 4)
        step = max(InkPen.width(), max(bounds.width,bounds.height) / divisions)
        guard !bounds.isEmpty, !bounds.isInfinite else { return }
        for item in items where item.monitor == monitor && !item.hidden && item.pin.area.valid {
            let pin = item.pin
            guard pin.style == .box || pin.style == .ring || pin.style == .label else { continue }
            // Keep the protocol's endpoints on the declared target rect.
            // A concrete drawing canvas adds the visual stroke clearance.
            let outline = InkOutline(pin, in: bounds, labelBox: labels[item.id], painted: canvas != nil)
            let narrow = min(outline.rect.width,outline.rect.height)
            let reach = sqrt(InkPen.width() * narrow)
            widestReach = max(widestReach,reach)
            let target = Target(id:item.id, outline:outline, decorative:pin.caption.isEmpty && pin.plate == nil,
                                reach:reach)
            let index = targets.count
            names[item.id] = index
            targets.append(target)
            guard index < UInt64.bitWidth else { continue }
            let region = target.outline.envelope
            for y in span(region.minY, region.maxY) {
                for x in span(region.minX, region.maxX) {
                    cells[Cell(x: x, y: y), default: 0] |= 1 << index
                }
            }
        }
    }

    private func span(_ a: CGFloat, _ b: CGFloat) -> ClosedRange<Int> {
        Int(floor(a / step))...Int(floor(b / step))
    }

    /// Boards admit up to 32 marks. One word unions overlapping cells and
    /// visits each candidate in display order without allocating an IndexSet.
    private struct Matches: Sequence, IteratorProtocol {
        var bits: UInt64
        var overflow: Range<Int>
        mutating func next() -> Int? {
            guard bits != 0 else { return overflow.popFirst() }
            let bit = bits.trailingZeroBitCount
            bits &= bits - 1
            return bit
        }
    }

    private func nearby(_ rect: CGRect) -> Matches {
        var bits: UInt64 = 0
        for y in span(rect.minY, rect.maxY) {
            for x in span(rect.minX, rect.maxX) {
                bits |= cells[Cell(x: x, y: y)] ?? 0
            }
        }
        return Matches(bits: bits, overflow: UInt64.bitWidth..<max(UInt64.bitWidth, targets.count))
    }

    func target(_ id: String?) -> Target? { id.flatMap { names[$0] }.map { targets[$0] } }

    private func blocked(_ start: CGPoint, _ end: CGPoint, excluding id: String) -> Bool {
        let region = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
        for index in nearby(region) {
            let other = targets[index]
            guard other.id != id, other.outline.clearance(start) > 0 else { continue }
            if other.outline.crosses(from: start, to: end) { return true }
        }
        return false
    }

    func best(near point: CGPoint, opposite: CGPoint) -> String? {
        let length = point.inkDistance(to:opposite)
        let reach = min(widestReach,length / 2)
        guard !targets.isEmpty, length.isFinite, length > InkPen.width(), reach > 0 else { return nil }
        let ux = (point.x - opposite.x) / length, uy = (point.y - opposite.y) / length
        let search = CGRect(x:point.x - reach,y:point.y - reach,width:2 * reach,height:2 * reach)
        var best: (target:Target, cost:CGFloat, blocked:Bool?)?
        var tied = false
        func obscured(_ target:Target) -> Bool {
            let contact = target.outline.exit(from:target.center,toward:opposite)
            return blocked(opposite,contact,excluding:target.id)
        }
        for index in nearby(search) {
            let item = targets[index], contour = item.outline
            let distance = contour.clearance(point)
            let budget = min(reach,item.reach)
            guard distance <= budget, contour.clearance(opposite) > 0 else { continue }
            // A broad unlabelled frame can surround a whole control group.
            // Its interior is not a target as large as the frame itself.
            if item.decorative && -distance > sqrt(InkPen.width() * min(bounds.width,bounds.height)) { continue }
            let dx = item.center.x - point.x, dy = item.center.y - point.y
            let across = abs(ux * dy - uy * dx)
            let span = (abs(ux) * contour.rect.height + abs(uy) * contour.rect.width) / 2
            // A small miss is admissible along the shaft, not orthogonally
            // onto an unrelated button just above or below its tip.
            if distance > InkPen.width() {
                let extended = CGPoint(x:point.x + ux * budget,y:point.y + uy * budget)
                guard contour.crosses(from:point,to:extended) else { continue }
            }
            let cost = max(0,distance) + InkPen.width() * across / max(span,InkPen.width())
            guard var prior = best else { best = (item,cost,nil); continue }
            // Prefer the first unobstructed silhouette, even when another
            // smaller object sits directly underneath it. Avoid shaft scans
            // unless two outlines genuinely compete for this endpoint.
            let priorBlocked = prior.blocked ?? obscured(prior.target)
            prior.blocked = priorBlocked
            best = prior
            let hidden = obscured(item)
            if priorBlocked != hidden {
                if !hidden { best = (item,cost,false); tied = false }
            } else if abs(cost - prior.cost) < InkPen.width() / 2 {
                tied = true
            } else if cost < prior.cost {
                best = (item,cost,hidden)
                tied = false
            }
        }
        return tied ? nil : best?.target.id
    }

    /// Choose a shared ray only when it fits both outlines and the free
    /// gap. Prefer the narrower target's centre, or the tip on equal spans.
    /// Recheck actual outlines rather than moving the two clipped points.
    func alignedRay(from start: Target, to end: Target) -> (CGPoint,CGPoint) {
        let p = start.center, q = end.center
        let a = start.outline.rect, b = end.outline.rect
        let dx = abs(p.x - q.x), dy = abs(p.y - q.y)
        let horizontal = dx > dy
        let gap = horizontal ? dx - (a.width + b.width) / 2 : dy - (a.height + b.height) / 2
        let first = horizontal ? a.height : a.width, second = horizontal ? b.height : b.width
        let drift = horizontal ? dy : dx
        guard drift > 0, drift <= InkPen.tolerance(extent:min(first,second),gap:gap) else { return (p,q) }
        for anchor in first < second ? [p,q] : [q,p] {
            let source = horizontal ? CGPoint(x:p.x,y:anchor.y) : CGPoint(x:anchor.x,y:p.y)
            let destination = horizontal ? CGPoint(x:q.x,y:anchor.y) : CGPoint(x:anchor.x,y:q.y)
            guard start.outline.clearance(source) < 0, end.outline.clearance(destination) < 0,
                  !blocked(source,destination,excluding:end.id) else { continue }
            return (source,destination)
        }
        return (p,q)
    }
}

/// Board copies with the same set of targets can share the spatial index.
/// The mutable cache is synchronized and never stores overlays or captions.
final class InkIndexStore: @unchecked Sendable {
    private let lock = NSLock()
    private var displays = [UInt32: (Monitor, InkTargetIndex)]()

    func index(on monitor: Monitor, items: [OverlayItem]) -> InkTargetIndex {
        lock.lock()
        defer { lock.unlock() }
        if let (screen, saved) = displays[monitor.id], screen == monitor { return saved }
        let current = InkTargetIndex(monitor: monitor, items: items)
        displays[monitor.id] = (monitor, current)
        return current
    }
}

/// Store semantic bindings separately from their projected drawing points.
/// A hidden or missing endpoint suppresses the connector. It may come back,
/// but a newly nearby object cannot silently take ownership of that end.
struct InkConnection: Sendable, Equatable {
    private(set) var start: String?
    private(set) var end: String?
    let origin: Spot
    let tip: Spot
    let automaticTail: Bool

    init?(_ arrow: OverlayItem, among group: [OverlayItem]) {
        self.init(arrow, index: InkTargetIndex(monitor: arrow.monitor, items: group))
    }

    init?(_ arrow: OverlayItem, index: InkTargetIndex) {
        guard arrow.pin.style == .pointer, !arrow.follows, !arrow.manuallyPositioned,
              !index.bounds.isEmpty, arrow.pin.area.valid, arrow.pin.origin?.valid != false else { return nil }
        let bounds = index.bounds
        let outline = InkOutline(arrow.pin, in: bounds)
        let p = outline.tail(arrow.pin, in: bounds), q = outline.center
        // The default tail is a drawing convenience, not a requested attachment.
        automaticTail = arrow.pin.origin == nil
        start = automaticTail ? nil : index.best(near: p, opposite: q)
        end = index.best(near: q, opposite: p)
        guard start != nil || end != nil else { return nil }
        origin = arrow.pin.origin ?? Spot((p.x - bounds.minX) / bounds.width, (p.y - bounds.minY) / bounds.height)
        tip = arrow.pin.area.center
    }

    /// A streamed diagram can deliver the other node in a later batch.
    /// Search only genuinely free endpoints, always at their original point.
    mutating func complete(in index: InkTargetIndex) {
        guard (!automaticTail && start == nil) || end == nil else { return }
        let p = origin.inRect(index.bounds), q = tip.inRect(index.bounds)
        if !automaticTail, start == nil, let node = index.best(near: p, opposite: q), node != end { start = node }
        if end == nil, let node = index.best(near: q, opposite: p), node != start { end = node }
    }

    func projected(on monitor: Monitor, among group: [OverlayItem]) -> (Spot, Spot)? {
        projected(in: InkTargetIndex(monitor: monitor, items: group))
    }

    func projected(in index: InkTargetIndex) -> (Spot, Spot)? {
        let a = index.target(start), b = index.target(end)
        guard (start == nil || a != nil), (end == nil || b != nil), !index.bounds.isEmpty else { return nil }
        var p = a?.center ?? origin.inRect(index.bounds)
        var q = b?.center ?? tip.inRect(index.bounds)
        if let a, let b { (p,q) = index.alignedRay(from:a,to:b) }
        let s = a?.outline.exit(from: p, toward: q) ?? p
        let e = b?.outline.exit(from: q, toward: p) ?? q
        // Overlapping targets have no visible space for a directed edge.
        guard (e.x - s.x) * (q.x - p.x) + (e.y - s.y) * (q.y - p.y) > 0 else { return nil }
        func unit(_ point: CGPoint) -> Spot {
            Spot((point.x - index.bounds.minX) / index.bounds.width,
                 (point.y - index.bounds.minY) / index.bounds.height).clamped()
        }
        return (unit(s), unit(e))
    }
}

extension OverlayItem {
    /// A row or column comes from a single neighbour. Its leading edge,
    /// centre and trailing edge are alternatives, never cumulative nudges.
    static func aligned(_ pin: Pin, on monitor: Monitor, with group: [OverlayItem], follows: Bool) -> Pin {
        guard !follows, pin.attachedTo == nil, pin.style == .ring || pin.style == .box,
              !pin.caption.isEmpty || pin.plate != nil, pin.area.valid, !monitor.bounds.isEmpty else { return pin }
        let canvas = CGRect(origin:.zero,size:monitor.bounds.size)
        let original = pin.area.rect(in:canvas)
        let neighbours = group.filter { $0.monitor == monitor && !$0.hidden && $0.id != pin.id }
        var adjusted = original
        for horizontal in [true,false] {
            let pos = horizontal ? original.minX : original.minY
            let length = horizontal ? original.width : original.height
            var winner: (position:CGFloat, length:CGFloat, cost:CGFloat)?
            for other in neighbours where !other.follows && other.pin.attachedTo == nil &&
                (other.pin.style == .ring || other.pin.style == .box) &&
                (!other.pin.caption.isEmpty || other.pin.plate != nil) {
                let guide = other.pin.area.rect(in:canvas)
                let span = horizontal ? guide.width : guide.height
                let start = horizontal ? guide.minX : guide.minY
                let gap = horizontal ? max(guide.minY-original.maxY,original.minY-guide.maxY)
                                     : max(guide.minX-original.maxX,original.minX-guide.maxX)
                let tolerance = InkPen.tolerance(extent:min(length,span),gap:gap)
                guard tolerance > 0 else { continue }
                let leading = start - pos, trailing = leading + span - length
                let centre = leading + (span - length) / 2
                let resize = max(abs(leading),abs(trailing),abs(span - length)) <= tolerance
                let shift = resize ? leading : [leading,centre,trailing].min { abs($0) < abs($1) }!
                guard abs(shift) <= tolerance else { continue }
                let cost = abs(shift) / tolerance + gap / (gap + length) * (InkPen.width() / length)
                if winner == nil || cost < winner!.cost { winner = (pos + shift,resize ? span : length,cost) }
            }
            guard let winner else { continue }
            if horizontal { adjusted.origin.x = winner.position; adjusted.size.width = winner.length }
            else { adjusted.origin.y = winner.position; adjusted.size.height = winner.length }
        }
        guard adjusted != original, canvas.contains(adjusted) else { return pin }
        // Two individually valid guides must not jointly cover a third node.
        for item in neighbours where item.pin.style != .pointer && item.pin.style != .line {
            let box = item.pin.area.rect(in:canvas)
            if !original.intersects(box) && adjusted.intersects(box) { return pin }
        }
        var result = pin
        result.area = Patch(adjusted.minX / canvas.width,adjusted.minY / canvas.height,
                            adjusted.width / canvas.width,adjusted.height / canvas.height)
        return result
    }

    mutating func align(with group: [OverlayItem]) {
        pin = Self.aligned(pin, on: monitor, with: group, follows: follows)
    }
}
