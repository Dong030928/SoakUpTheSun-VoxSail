import Foundation

extension Luma {
    /// The Swift build uses the same edge criteria and work bounds as the Rust path.
    /// Each segment coordinates a pair of horizontal edges; open horizontal lines
    /// must not turn into supposed controls.
    func scalarOutlines(limit: Int) -> [Patch] {
        let cap = min(256, max(1, limit))
        let w = width
        let h = height
        guard w >= 30, h >= 14, w <= 4096, h <= 4096 else { return [] }
        struct Edge { let left: Int, right: Int, y: Int }
        struct Box { let top: Edge, bottom: Edge }
        var accepted = [Box]()
        var active = [Edge]()
        var cost = 0
        let shortest = max(17, w / 60)
        func upright(_ x: Int, _ a: Int, _ b: Int) -> Bool {
            let start = max(0, x - 3)
            let stop = min(w - 1, x + 3)
            let total = min(b - a, 24)
            var misses = 0
            for k in 0..<total {
                let base = (a + (k * (b - a) + total / 2) / total) * w
                var supported = false
                for col in start..<stop where abs(Int(pixels[base + col]) - Int(pixels[base + col + 1])) >= 24 {
                    supported = true
                    break
                }
                if !supported {
                    misses += 1
                    if misses > 1 { return false }
                }
            }
            return true
        }
        rows: for y in 1..<h {
            var x = 0
            let origin = y * w
            while x < w {
                if abs(Int(pixels[origin + x]) - Int(pixels[origin + x - w])) < 26 {
                    x += 1
                    continue
                }
                let left = x
                repeat { x += 1 } while x < w && abs(Int(pixels[origin + x]) - Int(pixels[origin + x - w])) >= 26
                let length = x - left
                guard length >= shortest, length <= w * 3 / 4 else { continue }
                cost += active.count
                if cost > 1_200_000 || active.count > 4000 { break rows }
                let bottom = Edge(left: left, right: x, y: y)
                for edge in active.reversed() {
                    let dy = y - edge.y
                    if dy > max(h / 3, 16) { break }
                    guard dy >= 10, abs(edge.left - left) <= 3, abs(edge.right - x) <= 3,
                        length * 4 >= 3 * dy, length <= dy * 25
                    else { continue }
                    guard
                        !accepted.contains(where: { box in
                            abs(box.bottom.left - left) < 4 && abs(box.bottom.right - x) < 4
                                && abs(box.top.y - edge.y) < 4 && abs(box.bottom.y - y) < 4
                        }), upright(left, edge.y, y), upright(x, edge.y, y)
                    else { continue }
                    accepted.append(Box(top: edge, bottom: bottom))
                    if accepted.count >= cap { break rows }
                }
                active.append(bottom)
            }
            if y % 32 == 0 { active.removeAll { y - $0.y > h / 3 + 1 } }
        }
        return accepted.map { box in
            Patch(
                Double(box.bottom.left) / Double(w), Double(box.top.y) / Double(h),
                Double(box.bottom.right - box.bottom.left) / Double(w), Double(box.bottom.y - box.top.y) / Double(h))
        }
    }
}
