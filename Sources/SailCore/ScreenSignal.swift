import Foundation

/// Motion is evidence for timing only. The actual action and the next input
/// are checked against the original, unmasked snapshots by the navigator.
struct FrameResponse {
    let changed: Bool
    let targetMoved: Bool
    let broad: Bool

    init(_ current: Snapshot, after prior: Snapshot, sensitive: Bool, target: Patch?, editing: Bool = false) {
        guard current.monitor == prior.monitor, current.focus.sameWindow(as: prior.focus),
              let now = current.sample, let old = prior.sample,
              now.width == old.width, now.height == old.height else {
            changed = current.significantlyDiffers(from: prior)
            targetMoved = false
            broad = changed
            return
        }
        guard now.pixels != old.pixels else {
            changed = false
            targetMoved = false
            broad = false
            return
        }
        let fraction = now.difference(from: old)
        broad = fraction > 0.18
        changed = fraction > 0.0035 || (sensitive && now.difference(from: old, threshold: 16) > 0.00012)
        if let target, target.valid {
            // A few typed glyphs can occupy a tiny fraction of a large editor.
            // This lower threshold influences timing only and cannot verify text.
            targetMoved = now.difference(from: old, area: target) > (editing ? 0.0015 : 0.02)
        } else {
            targetMoved = false
        }
    }
}

extension Snapshot {
    private func sameDisplayAndWindow(as other: Snapshot) -> Bool {
        monitor == other.monitor && monitors == other.monitors && focus.sameWindow(as: other.focus)
    }

    /// A progress strip may be much smaller than a significant page change.
    /// Two consecutive samples must show the same pixels displaced from the
    /// baseline. Width rejects carets, vertical spread rejects a single line.
    func persistentChange(comparedWith initial: Snapshot, also first: Snapshot) -> Bool {
        guard sameDisplayAndWindow(as: first) else { return false }
        guard sameDisplayAndWindow(as: initial) else { return true }
        guard let a = initial.sample, let b = first.sample, let c = sample else {
            return first.words == words && initial.words != words
        }
        guard a.width == b.width, b.width == c.width, a.height == b.height, b.height == c.height else {
            return b.width == c.width && b.height == c.height
        }
        let cursor = CursorFootprint(mouse, in: c)
        let previousCursor = CursorFootprint(first.mouse, in: c)
        let originalCursor = CursorFootprint(initial.mouse, in: c)
        let width = c.width, height = c.height
        let needed = max(12, c.pixels.count / 3_000), spread = max(4, width / 58)
        // Scan each changed row once, stop when both extent and support
        // suffice. In particular, a reverted page never needs a second pass.
        return a.pixels.withUnsafeBufferPointer { original in
            b.pixels.withUnsafeBufferPointer { middle in
                c.pixels.withUnsafeBufferPointer { latest in
                    guard let origin = original.baseAddress, let prior = middle.baseAddress,
                          let now = latest.baseAddress else { return false }
                    var hits = 0, left = width, right = 0, firstRow = height
                    for y in (height / 35)..<(height - height / 40) {
                        let row = y * width
                        guard memcmp(origin + row, now + row, width) != 0 else { continue }
                        for x in 0..<width {
                            let i = row + x
                            let oldValue = Int(origin[i]), value = Int(now[i])
                            guard abs(oldValue - value) > 22 else { continue }
                            let intermediate = Int(prior[i])
                            guard abs(oldValue - intermediate) > 22, abs(intermediate - value) <= 30,
                                  !cursor.contains(x, y), !previousCursor.contains(x, y),
                                  !originalCursor.contains(x, y) else { continue }
                            hits += 1
                            left = min(left, x)
                            right = max(right, x)
                            firstRow = min(firstRow, y)
                            if hits >= needed, right - left >= spread, y > firstRow { return true }
                        }
                    }
                    return false
                }
            }
        }
    }

    func maybeChanged(since initial: Snapshot) -> Bool {
        guard sameDisplayAndWindow(as: initial) else { return true }
        guard let before = initial.sample, let after = sample else { return initial.words != words }
        guard before.width == after.width, before.height == after.height else { return true }
        if before.pixels == after.pixels { return false }
        return after.difference(from: before, threshold: 22) >= 1.0 / 3_000
    }
}
