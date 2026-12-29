import Foundation

/// Owned by one overlay view, or by a single snapshot render. Colours, clock
/// ticks and renewed edit grants do not affect placement. On a text or target
/// change the first affected plate invalidates only the remaining placements.
package final class InkLayoutCache {
    private struct Key: Equatable {
        let id: String
        let area: Patch
        let style: PenStyle
        let origin: Spot?
        let path: [Spot]
        let caption: String
        let size: LetterSize
        let connection: InkConnection?

        init(_ item: OverlayItem) {
            let pin = item.pin
            id = pin.id
            area = pin.area
            style = pin.style
            origin = pin.origin
            path = pin.path
            caption = pin.caption
            size = pin.lettering
            connection = item.connection
        }
    }
    private var canvas = CGRect.null
    private var isCompact = false
    private var exclusion: CGRect?
    private var textRegions = [Patch]()
    private var keys = [Key]()
    private var prior = [PinDrawing]()
    private var result = [PinDrawing]()
    private var screen: Monitor?
    private var admitted = 0

    package init() {}

    package func layout(_ items: [OverlayItem], bounds: CGRect, words: [Patch],
                        avoid: CGRect? = nil, compact: Bool = false, admittedCount: Int? = nil) -> [PinDrawing] {
        let count = max(0, min(items.count, admittedCount ?? items.count))
        let display = items.first?.monitor
        let sameSize = canvas == bounds && isCompact == compact && display == screen
        let next = items.map(Key.init)
        let sameRegion = sameSize && avoid == exclusion && words == textRegions
        if sameRegion && next == keys && count == admitted { return result }

        var occupied = words.map { $0.rect(in: bounds) }
        if let avoid { occupied.append(avoid) }
        var unchanged = sameRegion
        var drawings = [PinDrawing]()
        drawings.reserveCapacity(items.count)
        var labels = [String: CGRect]()
        for i in items.indices {
            let item = items[i]
            let previous = sameSize && i < prior.count ? prior[i] : nil
            unchanged = unchanged && i < keys.count && next[i] == keys[i]
            let drawing: PinDrawing
            if unchanged, let previous {
                drawing = previous
                if let box = drawing.captionBox { occupied.append(box) }
            } else {
                drawing = PinDrawing(item.pin, bounds: bounds, occupied: &occupied, compact: compact,
                                     measured: item.stroke, previous: previous)
            }
            drawings.append(drawing)
            if i < count, item.pin.style == .label, let box = drawing.captionBox { labels[item.id] = box }
        }
        prior = drawings
        // Resolve display-only clearance and the final position of label
        // plates without writing those adjustments to protocol coordinates.
        if let display {
            let edges = (0..<count).filter { items[$0].connection != nil }
            if !edges.isEmpty {
                let index = InkTargetIndex(monitor: display, items: Array(items.prefix(count)), labels: labels, canvas: bounds)
                for i in edges {
                    if let tie = items[i].connection { drawings[i].project(items[i].pin, connection: tie, in: index) }
                }
            }
        }
        screen = display
        admitted = count
        canvas = bounds
        isCompact = compact
        exclusion = avoid
        textRegions = words
        keys = next
        result = drawings
        return drawings
    }
}
