import Foundation

/// A diagnostic cue can move with its associated label. It can never supply a point for a click.
/// Text matches are preferred. For icons, a sparse brightness signature must be unique in both frames.
public enum TrackingResult: Sendable, Equatable {
    case stationary
    case shifted(Spot)
    case hidden, ambiguous, unavailable
}

public struct Landmark: Sendable {
    private let region: Patch
    private let wordKey: String?
    private let initialWord:Spot?
    private let grid: Tile?
    private let source: Monitor

    public init(_ region: Patch, in snapshot: Snapshot) {
        self.region = region
        self.source = snapshot.monitor
        let inside = snapshot.words.filter { region.contains($0.area.center) && !$0.text.trimmed.isEmpty }
        let label = inside.min {
            $0.area.center.distance(to: region.center) < $1.area.center.distance(to: region.center)
        }
        if let label, (try? WordLocator.locate(label.text, in: snapshot.words, partial: false)) != nil {
            wordKey = label.text.normalized
            initialWord = label.area.center
        } else {
            wordKey = nil
            initialWord = nil
        }
        self.grid = snapshot.sample.flatMap { Tile(region: region, original: $0) }
    }
    public func locate(in snapshot: Snapshot) -> TrackingResult {
        locate(in: snapshot, readings: nil)
    }

    private func locate(in snapshot: Snapshot, readings: [String:[WordBox]]?) -> TrackingResult {
        guard snapshot.monitor == source else { return .unavailable }
        if let wordKey, !snapshot.words.isEmpty {
            if let readings {
                guard let matches = readings[wordKey], let hit = matches.first else { return .hidden }
                return matches.count == 1 ? position(of: hit) : .ambiguous
            }
            var only: WordBox?
            for hit in snapshot.words where hit.text.normalized == wordKey {
                guard only == nil else { return .ambiguous }
                only = hit
            }
            return only.map(position(of:)) ?? .hidden
        }
        guard let grid, let current = snapshot.sample else { return .unavailable }
        return grid.find(in: current)
    }

    private func position(of hit:WordBox) -> TrackingResult {
        let p = initialWord ?? region.center, q = hit.area.center
        if p.distance(to:q) < 0.005 { return .stationary }
        if p == region.center { return .shifted(q) }
        let goal = Spot(region.center.x + (q.x-p.x), region.center.y + (q.y-p.y))
        return goal.valid ? .shifted(goal) : .hidden
    }

    /// A move suggested by other marks from the *same observation* only breaks a
    /// tie. An absent word or a conflicted scroll never becomes a made-up match.
    static func locateGroup(_ group:[Self], in snapshot:Snapshot) -> [TrackingResult] {
        // The index is valid for one frame only. Retain every occurrence
        // of a requested label, including duplicates needed to break ties.
        guard group.count > 1, !snapshot.words.isEmpty else { return group.map { $0.locate(in: snapshot) } }
        let wanted = Set(group.compactMap { $0.source == snapshot.monitor ? $0.wordKey : nil })
        guard !wanted.isEmpty else { return group.map { $0.locate(in: snapshot) } }
        var readings = [String:[WordBox]]()
        for box in snapshot.words {
            let key = box.text.normalized
            if wanted.contains(key) { readings[key, default: []].append(box) }
        }
        var results = group.map { $0.locate(in:snapshot, readings: readings) }
        guard group.count >= 3, results.contains(.ambiguous) else { return results }
        var moves = [Spot]()
        for i in group.indices {
            guard case .shifted(let q) = results[i] else { continue }
            let p = group[i].region.center
            if !group.indices.contains(where: { $0 < i && group[$0].region.center.distance(to:p) < 0.01 }) {
                moves.append(Spot(q.x-p.x,q.y-p.y))
            }
        }
        guard moves.count >= 2 else { return results }
        let clusters = moves.map { prediction in moves.filter { $0.distance(to:prediction) < 0.008 } }
        guard let best = clusters.max(by:{ $0.count < $1.count }), best.count > moves.count/2 else { return results }
        let x = best.reduce(0.0) { $0+$1.x }/Double(best.count)
        let y = best.reduce(0.0) { $0+$1.y }/Double(best.count)
        for i in group.indices where results[i] == .ambiguous {
            guard let key = group[i].wordKey, let hits = readings[key], let p = group[i].initialWord else { continue }
            let target = Spot(p.x+x,p.y+y)
            let matches = hits.filter { $0.area.center.distance(to:target) <= 0.012 }
            if matches.count == 1 { results[i] = group[i].position(of:matches[0]) }
        }
        return results
    }
}

struct Tile: Sendable {
    struct Dip: Sendable {
        let offset: Int
        let value: Int
    }
    let bounds: CGRect
    let center: Spot
    let width: Int
    let height: Int
    let trace: [Dip]
    let gate: Int

    init?(region: Patch, original: Luma) {
        guard region.valid else { return nil }
        center = region.center
        width = original.width
        height = original.height
        let page = CGRect(x: 0, y: 0, width: width, height: height)
        let box = region.rect(in: page)
        let rect = CGRect(
            x: box.midX - min(43, max(9, box.width / 2 + 3)), y: box.midY - min(25, max(8, box.height / 2 + 3)),
            width: min(86, max(18, box.width + 6)), height: min(50, max(16, box.height + 6))
        ).integral.intersection(page)
        guard rect.width >= 10, rect.height >= 9 else { return nil }
        bounds = rect
        let w = Int(rect.width)
        let h = Int(rect.height)
        var samples = [Dip]()
        var sum = 0
        let localWidth = original.width
        let base = Int(rect.minY) * localWidth + Int(rect.minX)
        for y in 0..<h {
            for x in 0..<w {
                let offset = y * localWidth + x
                let v = Int(original.pixels[base + offset])
                sum += v
                samples.append(Dip(offset: offset, value: v))
            }
        }
        let mean = sum / samples.count
        let deviation = samples.reduce(0) { $0 + abs($1.value - mean) } / samples.count
        guard deviation >= 5 else { return nil }
        // Find strong contrast distributed across the tile, then add samples of the surrounding surface.
        var peaks = [Int: Dip]()
        for sample in samples {
            let bucket = sample.offset % localWidth * 8 / w + 8 * (sample.offset / localWidth * 6 / h)
            if let last = peaks[bucket], abs(last.value - mean) >= abs(sample.value - mean) { continue }
            peaks[bucket] = sample
        }
        let extremes = peaks.values.sorted {
            if abs($0.value - mean) == abs($1.value - mean) { return $0.offset < $1.offset }
            return abs($0.value - mean) > abs($1.value - mean)
        }
        let backdrop = stride(from: 0, to: samples.count, by: max(1, samples.count / 42)).map { samples[$0] }
        trace = extremes + backdrop
        gate = min(15, max(5, deviation / 3))
        let result = find(in: original)
        guard result == .stationary else { return nil }
    }

    func find(in frame: Luma) -> TrackingResult {
        #if VOX_ENGINE && canImport(VoxCompute)
            if let position = acceleratedFind(in: frame) { return position }
        #endif
        return baselineFind(in: frame)
    }

    func baselineFind(in frame: Luma) -> TrackingResult {
        guard width == frame.width && height == frame.height else { return .unavailable }
        let limit = gate * trace.count
        var best = limit + 1
        var next = Int.max
        var found = CGPoint(x: -9999, y: -9999)
        let sizes = (width - Int(bounds.width), height - Int(bounds.height))
        for y in 0...sizes.1 {
            for x in 0...sizes.0 {
                let start = y * width + x
                var error = 0
                for (i, d) in trace.enumerated() {
                    error += abs(Int(frame.pixels[start + d.offset]) - d.value)
                    if error > limit || (i < 12 && error > gate * (i + 4) * 3) {
                        error = limit + 1
                        break
                    }
                }
                if error > limit { continue }
                let separate = abs(Int(found.x) - x) > 2 || abs(Int(found.y) - y) > 2
                if error < best {
                    if separate { next = best }
                    best = error
                    found = CGPoint(x: x, y: y)
                } else if separate {
                    next = min(next, error)
                }
            }
        }
        if best > limit { return .hidden }
        if next <= limit && next - best < trace.count * 4 { return .ambiguous }
        let delta = CGPoint(x: found.x - bounds.minX, y: found.y - bounds.minY)
        if abs(delta.x) <= 1 && abs(delta.y) <= 1 { return .stationary }
        return .shifted(Spot(center.x + delta.x / Double(width), center.y + delta.y / Double(height)).clamped())
    }
}

/// Two consistent observations are required before moving the ink or hiding a target.
public struct TrackFilter: Sendable {
    private var candidate: TrackingResult?
    public init() {}
    public mutating func accept(_ current: TrackingResult) -> TrackingResult? {
        defer { candidate = current }
        if case .shifted(let a) = candidate, case .shifted(let b) = current,
            a.distance(to: b) < 0.008
        {
            return current
        }
        return current == candidate && current != .unavailable ? current : nil
    }
}
