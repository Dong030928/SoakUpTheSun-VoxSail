import Foundation

extension Luma {
    /// A straight top edge on a rounded rectangle ends before it reaches
    /// the vertical sides. Find the two actual sides independently. These
    /// regions only nominate areas for a second OCR pass, never clicks.
    package func roundedControls(limit: Int = 64) -> [Patch] {
        guard (4...128).contains(limit), (200...2048).contains(width), (96...2048).contains(height) else {
            return []
        }
        struct Line { let y, first, last: Int }
        let stride = width
        let minimum = max(28, width / 25)
        let shortest = max(18, height / 45)
        let tallest = min(240, height / 5)
        let maximum = width * 53 / 100
        guard tallest >= shortest else { return [] }
        let samples = pixels
        var work = 0
        var found = [Patch]()
        var lines = [Line]()
        var window = 0

        // Search from outside in. A stroke, fill or shadow may create two
        // opposite transitions. Both sides must face the same way for nearly
        // the full central span, without filling a gap between unrelated rows.
        func side(seed: Int, outward: Int, top: Int, distance: Int) -> (x: Int, sign: Int)? {
            let extensionLimit = min(32, max(5, distance / 3))
            let inner = max(3, distance / 5)
            var delta = extensionLimit
            while delta >= -2 {
                let x = seed + outward * delta
                delta -= 1
                guard x > 0, x < stride else { continue }
                var up = 0
                var down = 0
                for step in 0..<15 {
                    let y = top + inner + (distance - 2 * inner) * step / 14
                    let n = y * stride + x
                    let difference = (Int(samples[n]) - Int(samples[n - 1])) * outward
                    if difference >= 20 { up += 1 }
                    if difference <= -20 { down += 1 }
                    if step + 1 - max(up, down) > 1 { break }
                }
                if max(up, down) >= 14 { return (x, up > down ? 1 : -1) }
            }
            return nil
        }

        for y in 1..<height {
            if y.isMultiple(of: 32), Task.isCancelled { return [] }
            while window < lines.count && y - lines[window].y > tallest { window += 1 }
            let start = y * stride
            var column = 0
            while column < stride {
                let idx = start + column
                guard abs(Int(samples[idx]) - Int(samples[idx - stride])) >= 22 else {
                    column += 1
                    continue
                }
                let left = column
                column += 1
                while column < stride {
                    let i = start + column
                    if abs(Int(samples[i]) - Int(samples[i - stride])) < 22 { break }
                    column += 1
                }
                let right = column
                let span = right - left
                guard (minimum...maximum).contains(span) else { continue }
                work += lines.count - window
                // Very dense patterns are not useful for a caption review.
                if work > 240_000 || lines.count > 4000 { return [] }
                for top in lines[window...] {
                    let depth = y - top.y
                    if depth < shortest { break }
                    if span * 2 < 3 * depth || span > 8 * depth { continue }
                    let tolerance = min(8, max(3, depth / 10))
                    guard abs(left - top.first) <= tolerance, abs(right - top.last) <= tolerance else { continue }
                    work += 90
                    let first = (left + top.first) / 2
                    let last = (right + top.last) / 2
                    guard let a = side(seed: first, outward: -1, top: top.y, distance: depth),
                        let b = side(seed: last, outward: 1, top: top.y, distance: depth),
                        a.sign == b.sign, abs((first - a.x) - (b.x - last)) <= tolerance,
                        b.x - a.x >= 2 * depth, b.x - a.x <= 8 * depth
                    else { continue }
                    let box = Patch(
                        Double(a.x) / Double(width), Double(top.y) / Double(height),
                        Double(b.x - a.x) / Double(width), Double(depth) / Double(height))
                    guard box.valid else { continue }
                    if !found.contains(where: { previous in
                        abs(previous.center.x - box.center.x) * Double(width) < 5
                            && abs(previous.center.y - box.center.y) * Double(height) < 5
                            && abs(previous.h - box.h) * Double(height) < 8
                    }) {
                        found.append(box)
                        if found.count > limit { return [] }
                    }
                }
                lines.append(Line(y: y, first: left, last: right))
            }
        }
        return found
    }
}
