import Foundation

/// Read-only traversal of changed samples. Rows that are byte-identical need no
/// per-pixel math. The visit closure can stop as soon as a decision is final.
extension Luma {
    @inline(__always)
    func scanMotion(from old: Luma, step: Int, threshold: Int, columns: Int, rows: Int,
                    until visit: (Int, Int, Int) -> Bool) -> Bool {
        precondition(step > 0 && columns > 0 && rows > 0)
        guard width == old.width, height == old.height else { return true }
        return pixels.withUnsafeBufferPointer { lhs in
            old.pixels.withUnsafeBufferPointer { rhs in
                guard let a = lhs.baseAddress, let b = rhs.baseAddress else { return false }
                for y in stride(from: 1, to: height, by: step) {
                    let row = a + y * width, baseline = b + y * width
                    guard memcmp(row, baseline, width) != 0 else { continue }
                    let band = y * rows / height * columns
                    for x in stride(from: 1, to: width, by: step) {
                        guard abs(Int(row[x]) - Int(baseline[x])) > threshold else { continue }
                        if visit(x, y, band + x * columns / width) { return true }
                    }
                }
                return false
            }
        }
    }
}

/// A cursor position is valid for its own sample only. Ignore both ends of
/// a move when measuring page activity. Input verification never uses this.
struct CursorFootprint {
    private let x: Int
    private let y: Int

    init(_ spot: Spot?, in sample: Luma) {
        if let spot, spot.valid {
            x = Int(spot.x * Double(sample.width))
            y = Int(spot.y * Double(sample.height))
        } else {
            x = -10
            y = -10
        }
    }

    @inline(__always)
    func contains(_ column: Int, _ row: Int) -> Bool {
        abs(column - x) < 3 && abs(row - y) < 4
    }
}

/// This mask affects only history sampling and long-wait reviews. A cell
/// becomes background after repeated activity and cools on every quiet frame.
struct MotionTiles: Sendable {
    private static let columns = 20, rows = 12
    private static let size = columns * rows

    private struct Cell: Sendable {
        var heat: UInt8 = 0
        var active = false
        var masked: Bool { heat >= 5 }

        mutating func cool() {
            active = false
            if heat > 0 { heat -= 1 }
        }

        mutating func light() {
            heat = min(8, heat + (active ? 2 : 1))
            active = true
        }
    }

    private var cells = [Cell](repeating: Cell(), count: size)
    private var warm = false
    var masked: Set<Int> { Set(cells.indices.filter { cells[$0].masked }) }
    var hasRecurringMotion: Bool { warm && cells.contains { $0.masked } }

    private mutating func decay() {
        guard warm else { return }
        warm = false
        for i in cells.indices where cells[i].heat > 0 {
            cells[i].cool()
            if cells[i].heat > 0 { warm = true }
        }
    }

    mutating func changed(_ frame: Snapshot, since prior: Snapshot) -> Bool {
        guard frame.canKeepCue(from: prior), let now = frame.sample, let old = prior.sample,
              now.width == old.width, now.height == old.height, now.width >= 64, now.height >= 48 else {
            self = Self()
            return frame.significantlyDiffers(from: prior) || frame.focus.field != prior.focus.field
        }
        if now.pixels == old.pixels {
            decay()
            return false
        }

        let menu = max(2, now.height / 30), right = now.width * 3 / 4
        let start = CursorFootprint(prior.mouse, in: now), end = CursorFootprint(frame.mouse, in: now)
        let area = now.pixels.count
        // The histogram belongs to this comparison only. Keep it off the heap
        // and update the persistent scores only after ruling out a page change.
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: Self.size) { histogram in
            histogram.initialize(repeating: 0)
            var hits = 0, populated = 0
            let broad = now.scanMotion(from: old, step: 2, threshold: 22,
                                       columns: Self.columns, rows: Self.rows) { x, y, index in
                guard !(y < menu && x > right), !start.contains(x, y), !end.contains(x, y) else { return false }
                histogram[index] += 1
                hits += 1
                if histogram[index] == 2 { populated += 1 }
                return populated > 146 || hits > area / 7
            }
            if broad {
                self = Self()
                return true
            }
            guard populated > 0 else {
                decay()
                return false
            }
            var foreground = 0
            warm = true
            for i in cells.indices {
                if histogram[i] < 2 {
                    if cells[i].heat > 0 { cells[i].cool() }
                } else {
                    cells[i].light()
                    if !cells[i].masked { foreground += histogram[i] }
                }
            }
            return foreground >= max(3, area / 16_000)
        }
    }
}

extension Snapshot {
    func motionReference(keepingWords: Bool) -> Snapshot {
        Snapshot(monitor: monitor, monitors: monitors, focus: focus, sample: sample,
                 words: keepingWords ? words : [], mouse: mouse, taken: taken, windowBounds: windowBounds)
    }
}

/// Observe the frames already delivered by the live reader. Only a confirmed
/// candidate can trigger thumbnail encoding. Keep one luminance reference.
struct StablePages: Sendable {
    private enum Change: Sendable { case foreground, page, detail }
    private struct Candidate: Sendable {
        let began: Date
        let change: Change
        var matches = 0
    }

    private var prior: Snapshot?
    private var candidate: Candidate?
    private var period: TimeInterval?
    private var tiles = MotionTiles()

    mutating func ready(_ frame: Snapshot, cadence: Cadence = Cadence()) -> Bool {
        guard !frame.focus.secure, !Boundary.restricted(frame.focus.bundle),
              frame.taken.timeIntervalSinceReferenceDate.isFinite, let sample = frame.sample else {
            self = Self()
            return false
        }
        if let prior, frame.taken <= prior.taken { return false }
        defer {
            prior = frame.motionReference(keepingWords: false)
            prior?.browserTitleID = frame.browserTitleID
        }
        let timing = cadence.normalized.detector
        // A missed batch cannot count as positive evidence of stillness.
        let continuity = min(timing.deadline, max(timing.minimum, (period ?? timing.quiet) * 5))
        guard let prior, let old = prior.sample, prior.monitor == frame.monitor,
              prior.monitors == frame.monitors, old.width == sample.width, old.height == sample.height,
              frame.taken.timeIntervalSince(prior.taken) <= continuity else {
            period = nil
            tiles = MotionTiles()
            candidate = Candidate(began: frame.taken, change: .page)
            return false
        }
        let gap = frame.taken.timeIntervalSince(prior.taken)
        // Bound one delayed capture's influence on the next page.
        let stride = period.map { ($0 * 3 + min(gap, $0 * 2)) / 4 } ?? gap
        period = stride
        let titleChanged = prior.browserTitleID != nil && frame.browserTitleID != nil
            && frame.browserTitleID != prior.browserTitleID
        if !frame.focus.sameWindow(as: prior.focus) || titleChanged {
            tiles = MotionTiles()
            candidate = Candidate(began: frame.taken, change: .foreground)
            return false
        }
        if tiles.changed(frame, since: prior) {
            let page = frame.windowBounds != prior.windowBounds || sample.difference(from: old) > 0.18
            candidate = Candidate(began: frame.taken, change: page ? .page : .detail)
            return false
        }
        guard var pending = candidate else { return false }
        pending.matches += 1
        candidate = pending
        let elapsed = frame.taken.timeIntervalSince(pending.began)
        let hold: TimeInterval
        let confirmations: Int
        if tiles.hasRecurringMotion {
            // Two alternating cycles distinguish a looping decoration from
            // a single flash. Do not archive each phase of the animation.
            confirmations = 4
            hold = max(timing.minimum, stride * 3)
        } else {
            switch pending.change {
            case .foreground:
                confirmations = 1
                hold = max(timing.quiet / 2, stride / 2)
            case .page:
                confirmations = 2
                hold = max(timing.quiet, stride)
            case .detail:
                confirmations = 2
                hold = max(timing.minimum, stride * 2)
            }
        }
        guard pending.matches >= confirmations, elapsed >= min(hold, timing.deadline) else { return false }
        candidate = nil
        return true
    }
}

