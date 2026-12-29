import CoreGraphics
import Foundation

/// Replacement concerns the requested text location, before obstruction
/// avoidance. A later layout pass may move a plate to keep both notes legible.
struct InkLabelReplacement {
    private struct Plate {
        let box: CGRect
        let font: CGFloat
    }
    private let monitor: Monitor
    private let bounds: CGRect
    private var plates: [Pin:Plate] = [:]

    init(monitor: Monitor) {
        self.monitor = monitor
        bounds = CGRect(origin:.zero,size:monitor.bounds.size)
    }

    private mutating func plate(_ pin: Pin) -> Plate? {
        if let cached = plates[pin] { return cached }
        var empty = [CGRect]()
        let drawing = PinDrawing(pin,bounds:bounds,occupied:&empty)
        guard let box = drawing.captionBox else { return nil }
        let measured = Plate(box:box,font:drawing.fontSize)
        plates[pin] = measured
        return measured
    }

    mutating func displaced(by pin: Pin, among items: [OverlayItem]) -> String? {
        guard !pin.caption.isEmpty, !bounds.isEmpty else { return nil }
        let requested = pin.area.rect(in:bounds)
        let pen = InkPen.width()
        let broad = CGFloat(LetterSize.huge.points) + pen
        var best: (id:String, distance:CGFloat)?
        var ambiguous = false
        for item in items where item.monitor == monitor && !item.hidden && !item.manuallyPositioned &&
            item.pin.style == .label && item.pin.attachedTo == nil && item.pin.lifetime != .pinned {
            let old = item.pin.area.rect(in:bounds)
            // Reject distinct anchors before measuring text. Nearby small
            // controls often have plates several times their own width.
            let dx = abs(requested.minX - old.minX), dy = abs(requested.minY - old.minY)
            guard dx <= broad, dy <= broad, old.insetBy(dx:-pen,dy:-pen).intersects(requested),
                  let prior = plate(item.pin), let proposed = plate(pin) else { continue }
            let hit = prior.box.intersection(proposed.box)
            let width = min(prior.box.width,proposed.box.width)
            let height = min(prior.box.height,proposed.box.height)
            guard !hit.isNull, hit.width > width / 2, hit.height > height / 2 else { continue }
            let em = min(prior.font,proposed.font)
            let distance = hypot(dx / min(width / 2,em + pen),dy / min(height / 2,em))
            guard distance < 1 else { continue }
            if let previous = best, abs(distance - previous.distance) * em < pen / 2 {
                ambiguous = true
            } else if best == nil || distance < best!.distance {
                best = (item.id,distance)
                ambiguous = false
            }
        }
        return ambiguous ? nil : best?.id
    }
}

/// Search free strips around the target rather than trying sides in a fixed
/// order. One sorted interval pass per strip handles long runs of OCR boxes.
public enum PanelPlacement {
    public static func label(size: CGSize, target: CGRect, canvas: CGRect, occupied: [CGRect]) -> CGRect {
        guard !canvas.isEmpty, !canvas.isInfinite, size.width > 0, size.height > 0 else { return .zero }
        let pen = InkPen.width()
        let margin = min(2 * pen,canvas.width / 8,canvas.height / 8)
        let frame = canvas.insetBy(dx:margin,dy:margin)
        let width = min(size.width,frame.width), height = min(size.height,frame.height)
        let gap = min(sqrt(pen * min(width,height)),min(frame.width,frame.height) / 4)
        let keep = target.insetBy(dx:-gap,dy:-gap)
        let blocked = occupied.compactMap { rect -> CGRect? in
            guard !rect.isEmpty, !rect.isInfinite else { return nil }
            let region = rect.insetBy(dx:-pen,dy:-pen)
            return region.intersects(frame) ? region : nil
        }
        var winner: (box:CGRect, cost:(CGFloat,CGFloat,CGFloat,CGFloat))?
        func area(_ box:CGRect, _ other:CGRect) -> CGFloat {
            let hit = box.intersection(other)
            return hit.isNull ? 0 : hit.width * hit.height
        }
        func consider(_ box: CGRect) {
            let covered = area(box,target)
            if let winner, covered > winner.cost.0 { return }
            let clutter = blocked.reduce(CGFloat(0)) { $0 + area(box,$1) }
            let separation = hypot(box.midX - target.midX,box.midY - target.midY)
            let inward = hypot(box.midX - frame.midX,box.midY - frame.midY)
            let cost = (covered,clutter,separation,inward)
            if winner == nil || cost < winner!.cost { winner = (box,cost) }
        }
        // Sweep vertically and horizontally, using the same scoring for
        // both. Project blockers into forbidden ranges of the plate origin.
        for vertical in [true,false] {
            func u(_ rect:CGRect) -> CGFloat { vertical ? rect.minX : rect.minY }
            func v(_ rect:CGRect) -> CGFloat { vertical ? rect.minY : rect.minX }
            func endU(_ rect:CGRect) -> CGFloat { vertical ? rect.maxX : rect.maxY }
            func endV(_ rect:CGRect) -> CGFloat { vertical ? rect.maxY : rect.maxX }
            let across = vertical ? width : height, along = vertical ? height : width
            let lo = v(frame), hi = endV(frame) - along
            let ideal = (v(target) + endV(target) - along) / 2
            let probes = [u(keep) - across, endU(keep), (u(target) + endU(target) - across) / 2,
                          u(frame), endU(frame) - across]
            var visited = Set<CGFloat>()
            for probe in probes {
                let origin = max(u(frame),min(probe,endU(frame) - across))
                guard visited.insert(origin).inserted else { continue }
                var free: CGFloat?
                func offer(_ start: CGFloat, _ end: CGFloat) {
                    guard start <= end else { return }
                    let value = max(start,min(ideal,end))
                    if free == nil || abs(value-ideal) < abs(free!-ideal) { free = value }
                }
                var spans = [(CGFloat,CGFloat)]()
                for obstacle in blocked + [keep] where endU(obstacle) > origin && u(obstacle) < origin + across {
                    spans.append((v(obstacle) - along,endV(obstacle)))
                }
                spans.sort { $0.0 < $1.0 }
                var cursor = lo
                for span in spans {
                    offer(cursor,min(hi,span.0))
                    cursor = max(cursor,span.1)
                    if cursor > hi { break }
                }
                offer(cursor,hi)
                // If the strip is packed, the target still takes precedence
                // over text. Compare clipped contact positions and edges.
                let options = free.map { [$0] } ?? [lo,hi,ideal,v(target) - along,endV(target)]
                for value in options {
                    let alongOrigin = max(lo,min(hi,value))
                    consider(CGRect(x:vertical ? origin : alongOrigin,y:vertical ? alongOrigin : origin,
                                    width:width,height:height))
                }
            }
        }
        return winner?.box ?? .zero
    }
}
