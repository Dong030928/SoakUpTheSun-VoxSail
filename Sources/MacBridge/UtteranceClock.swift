import Foundation

/// Short-lived evidence of *local* voice activity. Audio and transcripts are
/// deliberately absent. Completion of an ASR request never creates an onset.
struct UtteranceClock {
    private static let horizon: TimeInterval = 12
    private var runs = [TimeInterval]()
    private var anchor: (media: Int, local: TimeInterval)?

    mutating func observed(at first: TimeInterval) {
        guard first.isFinite, first >= 0, first > (runs.last ?? -.infinity) else { return }
        runs.removeAll { first - $0 > Self.horizon }
        runs.append(first)
    }

    /// Match each new turn at most once. Older captions may be arriving
    /// while the next turn is already in the capture buffer. A server offset
    /// can disambiguate runs, but cannot create or move local time evidence.
    mutating func claim(mediaMS: Int?, now: TimeInterval) -> TimeInterval? {
        guard now.isFinite else { return nil }
        runs.removeAll { now - $0 > Self.horizon }
        guard let earliest = runs.first, earliest <= now else { return nil }
        var index = 0
        if let anchor, let mediaMS {
            guard mediaMS > anchor.media else { return nil }
            let next = anchor.local + Double(mediaMS - anchor.media) / 1_000
            // The local activity detector separates on 750 ms of quiet.
            // A caption closer to a previous run must not spend the next one.
            let tolerance = LiveInputTiming.resetSeconds / 2
            guard let match = runs.firstIndex(where: { $0 <= now && abs(next - $0) < tolerance }) else {
                // If the service restarted its audio clock, reacquire an
                // anchor only from a future burst. Never guess across a gap.
                if next > now + tolerance || next < earliest - Self.horizon { self.anchor = nil }
                return nil
            }
            index = match
        }
        let began = runs[index]
        runs.removeFirst(index + 1)
        if let mediaMS, mediaMS >= 0 { anchor = (mediaMS, began) }
        return began
    }
}
