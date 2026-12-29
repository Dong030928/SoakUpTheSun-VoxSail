import Foundation

/// Numeric outcomes only. This value has nowhere to put a user's voice, text, or pictures.
public struct TrialReceipt: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case window, speech, relay, split }
    // Keep the existing numeric-only record. Receipts from earlier
    // versions without this optional field came from the default route.
    public enum RelayRoute: Int, Codable, Sendable, CaseIterable {
        case first = 1, reverse = 2, renamed = 3, changed = 4, closed = 5
        case twoDrafts = 6, twoDraftsReverse = 7

        public var twoUnfinishedFields: Bool { self == .twoDrafts || self == .twoDraftsReverse }
    }
    public var relayRoute: RelayRoute?
    /// Only counts from the fixed native practice fields. Never store a draft.
    public var interruptedCounts: [Int]?
    public var interruptionSummary: String? {
        guard kind == .relay, relayRoute?.twoUnfinishedFields == true, passed, clicks == 4, characters == 33,
            guardChecks == 9, let counts = interruptedCounts, counts.count == 2,
            (1..<15).contains(counts[0]), (1..<14).contains(counts[1])
        else { return nil }
        return "A 写到第 \(counts[0]) 字，B 写到第 \(counts[1]) 字。补齐了 \(29 - counts[0] - counts[1]) 个字，三页各保存一次。"
    }
    public func matches(_ requested: Kind, route: RelayRoute) -> Bool {
        kind == requested && (kind != .relay || (relayRoute ?? .first) == route)
    }
    public var kind: Kind
    public var time: Date
    public var passed: Bool
    public var durationMS: Int
    public var frames = 0
    public var reads = 0
    public var guardChecks = 0
    public var clicks = 0
    public var characters = 0
    public var hadSignal = false
    public init(_ kind: Kind, start: Date, now: Date = Date(), ok: Bool) {
        self.kind = kind
        time = now
        passed = ok
        durationMS = Int(min(86_400_000, max(0, now.timeIntervalSince(start) * 1000)))
    }
    public static func recognizesExample(_ utterance: Utterance) -> Bool {
        guard utterance.final, let steps = try? Commands.parse(utterance.words), steps.count == 1,
            case .direct(let action) = steps[0], case .scroll(-5, nil) = action.action
        else { return false }
        return true
    }
}
