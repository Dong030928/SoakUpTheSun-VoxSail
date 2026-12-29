import CoreGraphics
import Foundation

/// All coordinates in this file are display points. A move between two
/// subpaths takes no ink (notably, the move back to the arrowhead).
struct InkOutline: Equatable, Sendable {
    let rect: CGRect
    let style: PenStyle
    let radius: CGFloat
    private static let tilt = -0.025

    init(_ pin: Pin, in bounds: CGRect, labelBox: CGRect? = nil, painted: Bool = true) {
        let area = pin.area.rect(in: bounds)
        style = pin.style
        rect = style == .label ? labelBox ?? area : painted ? area.insetBy(dx: -5, dy: -4) : area
        radius = min(style == .label ? 10 : 6, rect.width / 2, rect.height / 2)
    }

    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    private var rotation: CGAffineTransform {
        CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .rotated(by: Self.tilt).translatedBy(x: -rect.midX, y: -rect.midY)
    }

    var envelope: CGRect { style == .ring ? rect.applying(rotation) : rect }

    func tail(_ pin: Pin, in bounds: CGRect) -> CGPoint {
        if let start = pin.origin { return start.inRect(bounds) }
        return CGPoint(
            x: min(bounds.maxX, max(bounds.minX, rect.midX + (rect.midX - bounds.minX < 130 ? 86 : -86))),
            y: min(bounds.maxY, max(bounds.minY, rect.midY + (rect.midY - bounds.minY < 90 ? 55 : -55))))
    }

    func path(_ pin: Pin, in bounds: CGRect) -> CGPath {
        let line = CGMutablePath()
        switch style {
        case .ring:
            line.addEllipse(in: rect, transform: rotation)
        case .box:
            line.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        case .line:
            if pin.path.count > 1 {
                line.addLines(between: pin.path.map { $0.inRect(bounds) })
            } else {
                line.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                line.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - 2),
                                  control: CGPoint(x: rect.midX, y: rect.maxY + 2))
            }
        case .pointer:
            return InkArrow(from: tail(pin, in: bounds), to: center).draw(through: 1)
        case .label:
            break
        }
        return line.copy()!
    }

    /// Negative inside. Rounded corners use the exact signed distance.
    /// Inside a ring, use the unit disk's depth scaled by the short radius.
    /// This lower bound is continuous at the centre even after rotation.
    func clearance(_ point: CGPoint) -> CGFloat {
        let p = style == .ring ? point.applying(rotation.inverted()) : point
        let x = abs(p.x - rect.midX), y = abs(p.y - rect.midY)
        if style == .ring {
            let norm = hypot(2 * x / rect.width, 2 * y / rect.height)
            if norm <= 1 { return (norm - 1) * min(rect.width, rect.height) / 2 }
            return hypot(x, y) * (1 - 1 / norm)
        }
        let u = x - rect.width / 2 + radius, v = y - rect.height / 2 + radius
        return hypot(max(0, u), max(0, v)) + min(0, max(u, v)) - radius
    }

    /// Test the shaft against the ink silhouette. For the ellipse, reduce
    /// the segment to unit-circle space. A rounded rectangle is the union
    /// of two strips and four disks.
    func crosses(from a: CGPoint, to b: CGPoint) -> Bool {
        func disk(_ p: CGPoint, _ q: CGPoint, _ center: CGPoint, _ r: CGFloat) -> Bool {
            let dx = q.x - p.x, dy = q.y - p.y
            let projection = (center.x - p.x) * dx + (center.y - p.y) * dy
            let t = max(0, min(1, projection / max(.ulpOfOne, dx * dx + dy * dy)))
            return p.blend(q, by: t).inkDistance(to: center) <= r
        }
        if style == .ring {
            func unit(_ point: CGPoint) -> CGPoint {
                let p = point.applying(rotation.inverted())
                return CGPoint(x: 2 * (p.x - rect.midX) / rect.width, y: 2 * (p.y - rect.midY) / rect.height)
            }
            return disk(unit(a), unit(b), .zero, 1)
        }
        func strip(_ box: CGRect) -> Bool {
            var lo: CGFloat = 0, hi: CGFloat = 1
            func clip(_ start: CGFloat, _ end: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> Bool {
                if start == end { return start >= lower && start <= upper }
                let u = (lower - start) / (end - start), v = (upper - start) / (end - start)
                lo = max(lo, min(u, v))
                hi = min(hi, max(u, v))
                return lo <= hi
            }
            return clip(a.x, b.x, box.minX, box.maxX) && clip(a.y, b.y, box.minY, box.maxY)
        }
        guard strip(rect) else { return false }
        if strip(rect.insetBy(dx: radius, dy: 0)) || strip(rect.insetBy(dx: 0, dy: radius)) { return true }
        for x in [rect.minX + radius, rect.maxX - radius] {
            for y in [rect.minY + radius, rect.maxY - radius] {
                if disk(a, b, CGPoint(x: x, y: y), radius) { return true }
            }
        }
        return false
    }

    /// The endpoints may be aligned slightly off centre. Solve the exit
    /// on an edge, the relevant rounded corner or the transformed ellipse.
    func exit(from point: CGPoint, toward outside: CGPoint) -> CGPoint {
        func diskExit(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ radius: CGFloat) -> CGPoint {
            let speed = dx * dx + dy * dy
            guard speed > 0 else { return outside }
            let dot = x * dx + y * dy
            let det = dot * dot - speed * (x * x + y * y - radius * radius)
            let t = (sqrt(max(0, det)) - dot) / speed
            return point.blend(outside, by: min(1, max(0, t)))
        }
        if style == .ring {
            let inverse = rotation.inverted()
            let a = point.applying(inverse), b = outside.applying(inverse)
            return diskExit(2 * (a.x - rect.midX) / rect.width, 2 * (a.y - rect.midY) / rect.height,
                            2 * (b.x - a.x) / rect.width, 2 * (b.y - a.y) / rect.height, 1)
        }
        let dx = outside.x - point.x, dy = outside.y - point.y
        let tx = dx == 0 ? .infinity : ((dx > 0 ? rect.maxX : rect.minX) - point.x) / dx
        let ty = dy == 0 ? .infinity : ((dy > 0 ? rect.maxY : rect.minY) - point.y) / dy
        let hit = point.blend(outside, by: min(1, tx, ty))
        let x = min(rect.maxX - radius, max(rect.minX + radius, hit.x))
        let y = min(rect.maxY - radius, max(rect.minY + radius, hit.y))
        if x == hit.x || y == hit.y { return hit }
        return diskExit(point.x - x, point.y - y, dx, dy, radius)
    }
}

/// The shaft and wings are already straight. Keep their exact three
/// lengths until layout has resolved the final target, avoiding a native
/// path and a second decomposition for the intermediate candidate.
private struct InkArrow {
    private static let wing: CGFloat = 14
    let start: CGPoint
    let tip: CGPoint
    let shaft: CGFloat
    var length: CGFloat { shaft + 2 * Self.wing }

    init(from start: CGPoint, to tip: CGPoint) {
        self.start = start
        self.tip = tip
        shaft = start.inkDistance(to: tip)
    }

    func draw(through fraction: CGFloat) -> CGPath {
        let line = CGMutablePath()
        guard fraction > 0 else { return line }
        let distance = min(1, fraction) * length
        line.move(to: start)
        if distance < shaft {
            line.addLine(to: start.blend(tip, by: distance / shaft))
        } else {
            line.addLine(to: tip)
            let angle = atan2(start.y - tip.y, start.x - tip.x)
            var remaining = distance - shaft
            for side in [-0.48, 0.48] where remaining > 0 {
                let extent = min(remaining, Self.wing)
                line.move(to: tip)
                line.addLine(to: CGPoint(x: tip.x + extent * cos(angle + side), y: tip.y + extent * sin(angle + side)))
                remaining -= extent
            }
        }
        return line.copy()!
    }
}

extension CGPoint {
    fileprivate func blend(_ other: CGPoint, by t: CGFloat) -> CGPoint {
        CGPoint(x: x + t * (other.x - x), y: y + t * (other.y - y))
    }
    func inkDistance(to other: CGPoint) -> CGFloat { hypot(other.x - x, other.y - y) }
}

/// The path is immutable and owned by this value. Its arc table is built
/// once per change of shape, never once per frame, and is shared by copies.
package final class InkStroke: @unchecked Sendable, Equatable {
    private struct Key: Equatable {
        let style: PenStyle
        let area: Patch
        let origin: Spot?
        let path: [Spot]
        let bounds: CGRect

        init(_ pin: Pin, _ bounds: CGRect) {
            style = pin.style
            area = pin.area
            origin = style == .pointer ? pin.origin : nil
            path = style == .line ? pin.path : []
            self.bounds = bounds
        }
    }
    private let key: Key
    private enum Shape { case native(CGPath), arrow(InkArrow) }
    private let shape: Shape
    package var path: CGPath {
        switch shape {
        case .native(let path): return path
        case .arrow(let arrow): return arrow.draw(through: 1)
        }
    }
    package let length: CGFloat
    private let legs: [Leg]
    private let samples: [Sample]

    package static func == (lhs: InkStroke, rhs: InkStroke) -> Bool {
        lhs === rhs || lhs.key == rhs.key
    }
    func matches(_ pin: Pin, in bounds: CGRect) -> Bool { key == Key(pin, bounds) }

    private struct Sample {
        let distance: CGFloat
        let t: CGFloat
    }

    /// Quadratics are elevated exactly to cubics. Straight legs have no
    /// controls or table entries, so a long freehand line stays inexpensive.
    private struct Leg {
        let from: CGPoint
        let to: CGPoint
        let handles: (CGPoint, CGPoint)?
        let newSubpath: Bool
        let close: Bool
        let start: CGFloat
        let end: CGFloat
        let indices: Range<Int>

        func parameter(at distance: CGFloat, samples: [Sample]) -> CGFloat {
            if distance >= end { return 1 }
            guard !indices.isEmpty else { return (distance - start) / (end - start) }
            var lo = indices.lowerBound, hi = indices.upperBound - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if samples[mid].distance <= distance { lo = mid } else { hi = mid }
            }
            let a = samples[lo], b = samples[hi]
            guard b.distance > a.distance else { return a.t }
            return a.t + (b.t - a.t) * (distance - a.distance) / (b.distance - a.distance)
        }

        func draw(in path: CGMutablePath, through t: CGFloat) {
            if newSubpath { path.move(to: from) }
            guard let (c, d) = handles else {
                if close && t == 1 { path.closeSubpath() }
                else { path.addLine(to: t == 1 ? to : from.blend(to, by: t)) }
                return
            }
            if t == 1 {
                path.addCurve(to: to, control1: c, control2: d)
                return
            }
            let a = from.blend(c, by: t), b = c.blend(d, by: t), e = d.blend(to, by: t)
            let f = a.blend(b, by: t), g = b.blend(e, by: t)
            path.addCurve(to: f.blend(g, by: t), control1: a, control2: f)
        }
    }

    init(_ pin: Pin, in bounds: CGRect) {
        key = Key(pin, bounds)
        let outline = InkOutline(pin, in: bounds)
        if pin.style == .pointer {
            let arrow = InkArrow(from: outline.tail(pin, in: bounds), to: outline.center)
            shape = .arrow(arrow)
            length = arrow.length
            legs = []
            samples = []
            return
        }
        let native = outline.path(pin, in: bounds)
        shape = .native(native)
        var table = [Sample](), pieces = [Leg]()
        var previous = CGPoint.zero, first = CGPoint.zero, penUp = true, total: CGFloat = 0

        // Also check handle positions against a uniform chord. Flatness
        // alone misses a perfectly straight Bézier with nonuniform speed.
        func sample(_ p: CGPoint, _ c: CGPoint, _ d: CGPoint, _ q: CGPoint,
                    _ t0: CGFloat, _ t1: CGFloat, _ depth: Int) {
            let chord = p.inkDistance(to: q)
            let polygon = p.inkDistance(to: c) + c.inkDistance(to: d) + d.inkDistance(to: q)
            if depth >= 14 || (polygon - chord <= 0.01 &&
                c.inkDistance(to: p.blend(q, by: 1 / 3)) <= 0.12 &&
                d.inkDistance(to: p.blend(q, by: 2 / 3)) <= 0.12) {
                total += (polygon + chord) * 0.5
                table.append(Sample(distance: total, t: t1))
                return
            }
            let a = p.blend(c, by: 0.5), b = c.blend(d, by: 0.5), e = d.blend(q, by: 0.5)
            let f = a.blend(b, by: 0.5), g = b.blend(e, by: 0.5)
            let middle = f.blend(g, by: 0.5), t = (t0 + t1) * 0.5
            sample(p, a, f, middle, t0, t, depth + 1)
            sample(middle, g, e, q, t, t1, depth + 1)
        }

        native.applyWithBlock { entry in
            let primitive = entry.pointee, points = primitive.points
            let next: CGPoint
            var handles: (CGPoint, CGPoint)?
            switch primitive.type {
            case .moveToPoint:
                first = points[0]
                previous = first
                penUp = true
                return
            case .addLineToPoint: next = points[0]
            case .addQuadCurveToPoint:
                next = points[1]
                handles = (previous.blend(points[0], by: 2 / 3), next.blend(points[0], by: 2 / 3))
            case .addCurveToPoint:
                next = points[2]
                handles = (points[0], points[1])
            case .closeSubpath: next = first
            @unknown default: return
            }
            let offset = total, mark = table.count
            if let (c, d) = handles {
                table.append(Sample(distance: offset, t: 0))
                sample(previous, c, d, next, 0, 1, 0)
            } else {
                total += previous.inkDistance(to: next)
            }
            if total > offset {
                pieces.append(Leg(from: previous, to: next, handles: handles, newSubpath: penUp,
                                  close: primitive.type == .closeSubpath, start: offset, end: total,
                                  indices: mark..<table.count))
                penUp = false
            }
            previous = next
        }
        length = total
        legs = pieces
        samples = table
    }

    package func prefix(_ fraction: Double) -> CGPath {
        if case .arrow(let arrow) = shape { return arrow.draw(through: fraction) }
        if fraction >= 1 { return path }
        let partial = CGMutablePath()
        guard fraction > 0 else { return partial }
        let distance = length * fraction
        for leg in legs {
            guard leg.start < distance else { break }
            leg.draw(in: partial, through: leg.parameter(at: distance, samples: samples))
        }
        return partial
    }
}
