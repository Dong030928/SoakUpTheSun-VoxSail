import Accelerate
import Foundation

/// Boundaries are PCM sample positions, independent of a Data slice's index.
/// Keep every sample, including silence. No raw audio enters the score table.
enum RecordingSegments {
    private static let sampleBytes = MemoryLayout<Int16>.size
    private static let binsPerSecond = 50
    private static let bin = VoiceWire.rate / binsPerSecond

    private struct Cut {
        let sample: Int
        let score: Double
        var previous = 0
    }

    static func pieces(_ raw: Data, limit: Int) throws -> [Data] {
        try Task.checkCancellation()
        guard raw.count > limit else { return [raw] }
        let samples = raw.count / sampleBytes, capacity = limit / sampleBytes
        let count = (samples + capacity - 1) / capacity
        let minimum = samples / (2 * count)
        // A pause outside every feasible boundary can never be used.
        // Include the local noise context, then merge overlapping scans.
        var scans = [Range<Int>]()
        for i in 1..<count {
            let low = max(i * minimum, samples - (count-i) * capacity)
            let high = min(i * capacity, samples - (count-i) * minimum)
            guard low < high else { continue }
            var first = max(0,low/VoiceWire.rate-3) * VoiceWire.rate
            let last = min(samples,(high/VoiceWire.rate+4) * VoiceWire.rate)
            if let previous = scans.last, previous.upperBound >= first {
                first = previous.lowerBound
                scans.removeLast()
            }
            scans.append(first..<last)
        }
        var options = [Cut]()
        for scan in scans {
            let a = raw.startIndex + scan.lowerBound * sampleBytes
            let b = raw.startIndex + scan.upperBound * sampleBytes
            let levels = try envelope(raw[a..<b])
            options += try pauses(levels).map { Cut(sample:scan.lowerBound + $0.sample,score:$0.score) }
        }
        let boundaries = try plan(options, samples: samples, capacity: capacity, count: count)
        var result = [Data]()
        result.reserveCapacity(count)
        for (a,b) in zip(boundaries, boundaries.dropFirst()) {
            try Task.checkCancellation()
            let start = raw.startIndex + a * sampleBytes, end = raw.startIndex + b * sampleBytes
            // Slices share the original recording until the multipart body
            // is assembled. Nothing mutates this immutable PCM storage.
            result.append(raw[start..<end])
        }
        return result
    }

    /// Log power for complete 20 ms bins. The final partial bin still
    /// belongs to the final upload. Both supported Mac architectures use
    /// little-endian samples. A sliced Data can start at an odd address.
    private static func envelope(_ raw: Data) throws -> [Int] {
        try raw.withUnsafeBytes { bytes in
            var levels = [Int]()
            let windows = bytes.count / (sampleBytes * bin)
            levels.reserveCapacity(windows)
            guard let base = bytes.baseAddress else { return levels }
            let aligned = Int(bitPattern: base).isMultiple(of: MemoryLayout<Int16>.alignment)
            var scratch = [Float](repeating: 0, count: bin)
            let n = vDSP_Length(bin)
            try scratch.withUnsafeMutableBufferPointer { samples in
                guard let buffer = samples.baseAddress else { return }
                for index in 0..<windows {
                    if index.isMultiple(of: binsPerSecond) { try Task.checkCancellation() }
                    let input = base.advanced(by: index * bin * sampleBytes)
                    if aligned {
                        vDSP_vflt16(input.assumingMemoryBound(to: Int16.self), 1, buffer, 1, n)
                    } else {
                        for i in 0..<bin {
                            buffer[i] = Float(input.loadUnaligned(fromByteOffset: i * sampleBytes, as: Int16.self))
                        }
                    }
                    var power: Float = 0
                    vDSP_measqv(buffer, 1, &power, n)
                    levels.append(Int((10 * log10f(1 + power)).rounded()))
                }
            }
            return levels
        }
    }

    /// Estimate local background and active speech from the surrounding
    /// five seconds. A short click cannot set the speech level. A single
    /// digitally muted sample cannot set the estimated noise floor.
    private static func pauses(_ levels: [Int]) throws -> [Cut] {
        let width = binsPerSecond
        var best = [Cut?](repeating: nil, count: (levels.count + width - 1) / width)
        func offer(_ sample: Int, quality: Double) {
            let index = sample / VoiceWire.rate
            if (best[index]?.score ?? 0) < quality { best[index] = Cut(sample:sample, score:quality) }
        }
        var start: Int?
        var contrast = 0
        func finish(at end: Int) {
            guard let first = start else { return }
            defer { start = nil; contrast = 0 }
            let span = end - first
            guard first > 0, end < levels.count, span >= 3 else { return }
            // Require an unbroken gap. Give diminishing returns to silence
            // longer than a breath, so a lengthy mute cannot swamp balance.
            let depth = min(1, Double(contrast) / Double(15 * span))
            let duration = log1p(Double(min(span, width)) / 6) / log1p(Double(width) / 6)
            let reward = duration * (0.5 + depth * 0.5)
            offer((first + end) * bin / 2, quality: reward)
            if span > width {
                for i in stride(from: first + width/2, to: end - width/2, by: width) {
                    offer(i * bin, quality:reward)
                }
            }
        }
        for base in stride(from: 0, to: levels.count, by: width) {
            try Task.checkCancellation()
            let context = max(0,base-2*width)..<min(levels.count,base+3*width)
            var histogram = [Int](repeating:0, count:92)
            for index in context { histogram[levels[index]] += 1 }
            func percentile(_ rank: Int) -> Int {
                var needed = (context.count * rank + 99) / 100
                for i in histogram.indices {
                    needed -= histogram[i]
                    if needed <= 0 { return i }
                }
                return histogram.count - 1
            }
            let noise = percentile(20), speech = percentile(85)
            // Halfway in dB, with a minimum 6 dB dip and bounded sensitivity
            // to rooms where the microphone applies a hard noise gate.
            let threshold = speech - min(12, max(6, (speech - noise) / 2))
            for i in base..<min(levels.count,base+width) {
                let level = levels[i]
                if level == 0 || level <= threshold {
                    if start == nil { start = i }
                    contrast += max(0, speech - level)
                } else {
                    finish(at:i)
                }
            }
        }
        // A trailing quiet tail has no following words to separate.
        return best.compactMap { $0 }
    }

    /// Find the best joint set of pauses for the minimum possible number
    /// of requests. The evenly spaced path always exists, even if no quiet
    /// interval is available or the duration exactly fills every request.
    private static func plan(_ options: [Cut], samples: Int, capacity: Int, count: Int) throws -> [Int] {
        let mean = Double(samples) / Double(count)
        let minimum = samples / (2 * count)
        var stages = [[Cut(sample:0,score:0)]]
        for i in 1...count {
            try Task.checkCancellation()
            let remaining = count - i
            let low = max(i * minimum, samples - remaining * capacity)
            let high = min(i * capacity, samples - remaining * minimum)
            var candidates = options.filter { low <= $0.sample && $0.sample <= high }
            candidates.append(Cut(sample:samples * i / count,score:0))
            let prior = stages[i-1]
            var layer = [Cut]()
            for cut in candidates {
                var winner = Cut(sample:cut.sample,score:-.infinity)
                for (index, last) in prior.enumerated() {
                    let length = cut.sample - last.sample
                    guard length >= minimum, length <= capacity else { continue }
                    let difference = Double(length) / mean - 1
                    let value = last.score + cut.score - difference * difference
                    if value > winner.score { winner = Cut(sample:cut.sample,score:value,previous:index) }
                }
                if winner.score.isFinite { layer.append(winner) }
            }
            stages.append(layer)
        }
        var index = 0, result = [Int]()
        for stage in stages.reversed() {
            guard stage.indices.contains(index) else { throw SailError("不能完整拆分这段语音，未上传。") }
            result.append(stage[index].sample)
            index = stage[index].previous
        }
        result.reverse()
        // A chosen pause may move the ideal split for later speech-only
        // regions. Even out those spans while keeping all chosen pauses.
        let fixed = Set(options.map(\.sample))
        var left = 0
        for right in 1...count where right == count || fixed.contains(result[right]) {
            let length = result[right] - result[left]
            for part in (left+1)..<right {
                result[part] = result[left] + length * (part - left) / (right - left)
            }
            left = right
        }
        return result
    }
}
