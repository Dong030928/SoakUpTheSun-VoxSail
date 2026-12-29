import Foundation

/// Lost targets and the initial review take priority. Only a real interaction
/// can schedule cleanup, at most once per pinned revision.
struct MarkReview {
    enum Reason: String, Sendable {
        case review, lost, tidy
        var directions: String {
            switch self {
            case .review: return "一起复核本轮所有标记的实际位置与可读性，避免挡住内容。"
            case .lost: return "跟踪的目标已消失，仅当确认同一目标在画面中的新位置时才移动标记。"
            case .tidy: return "只清理已不适用的固定文字，仍有用或不确定的保留。"
            }
        }
    }
    private(set) var pending = Set<UUID>()
    private var reportedMissing = Set<UUID>()
    private var attempts = 0
    private var readyAt: TimeInterval = 0
    private(set) var active = false
    private var batch = Set<UUID>()
    private var consumed = Set<UUID>()
    private(set) var tidyOffer = Set<UUID>()
    private var readBy: TimeInterval = 0
    private var tidyAt: TimeInterval?

    mutating func begin(_ shown: [OverlayItem], changed: Set<UUID>, at now: TimeInterval) {
        active = now.isFinite
        pending = changed.intersection(shown.map(\.revision))
        reportedMissing.removeAll(keepingCapacity: true)
        readyAt = now + 0.15
        attempts = 0
        consumed.formIntersection(shown.map(\.revision))
        batch.removeAll(keepingCapacity: true)
        tidyOffer.removeAll(keepingCapacity: true)
        tidyAt = nil
        updateBatch(shown, at: now)
    }

    mutating func end() {
        active = false
        pending.removeAll()
        tidyOffer.removeAll()
        tidyAt = nil
    }

    private mutating func updateBatch(_ shown: [OverlayItem], at now: TimeInterval) {
        let pinned = shown.filter(Self.canTidy)
        let revisions = Set(pinned.map(\.revision))
        guard revisions != batch else { return }
        batch = revisions
        tidyAt = nil
        let effort = pinned.reduce(0.0) { $0 + InkReading.effort($1.pin.caption) }
        readBy = now + min(180, 6 + Double(pinned.count) * 1.5 + effort)
    }

    mutating func touched(_ now: TimeInterval, shown: [OverlayItem]? = nil) {
        guard active, now.isFinite, attempts < 2 else { return }
        if let shown { updateBatch(shown, at: now) }
        guard !batch.isSubset(of: consumed) else { return }
        tidyAt = max(readBy, now + 4)
    }

    // Permission being unavailable is not a new interaction.
    mutating func unavailable() { tidyAt = nil }

    func matchesBatch(_ shown: [OverlayItem]) -> Bool {
        batch == Set(shown.lazy.filter(Self.canTidy).map(\.revision))
    }

    mutating func next(_ shown: [OverlayItem], at now: TimeInterval) -> Reason? {
        guard active, now.isFinite else { return nil }
        updateBatch(shown, at: now)
        let missing = Set(shown.lazy.filter(\.hidden).map(\.revision))
        let newlyLost = !missing.isSubset(of: reportedMissing)
        reportedMissing = missing
        if newlyLost {
            pending.removeAll()
            return .lost
        }
        if !pending.isEmpty {
            pending.formIntersection(shown.lazy.filter { !$0.hidden }.map(\.revision))
            if !pending.isEmpty && now >= readyAt {
                pending.removeAll()
                return .review
            }
        }
        if pending.isEmpty, attempts < 2, let due = tidyAt, now >= due {
            tidyAt = nil
            tidyOffer = batch.subtracting(consumed)
            guard !tidyOffer.isEmpty else { return nil }
            consumed.formUnion(tidyOffer)
            attempts += 1
            return .tidy
        }
        return nil
    }

    static func canTidy(_ item: OverlayItem) -> Bool {
        !item.hidden && item.pin.lifetime == .pinned && !item.pin.caption.trimmed.isEmpty
    }

    func canWait(_ shown: [OverlayItem], tracking: Bool = true) -> Bool {
        delay(for: shown, tracking: tracking, at: 0) != nil
    }

    func delay(for shown: [OverlayItem], tracking: Bool, at now: TimeInterval) -> TimeInterval? {
        guard active, now.isFinite else { return nil }
        if shown.contains(where: { pending.contains($0.revision) || ($0.hidden && !reportedMissing.contains($0.revision)) }) {
            return max(0, readyAt - now)
        }
        // Keep the existing tracking cadence. A stationary batch without a
        // tracked target needs only a single wake at the reading deadline.
        if tracking && shown.contains(where: \.follows) { return 0.6 }
        guard let tidyAt, attempts < 2, matchesBatch(shown) else { return nil }
        return max(0, tidyAt - now)
    }
}

extension InkBoard {
    /// Validate against the offered snapshot, stage against a private copy,
    /// then check all indirect changes (including dependent arrows) before
    /// commit. No foreground actions can enter this channel.
    mutating func applyReview(_ proposal: Proposal, reason: MarkReview.Reason, offered: [OverlayItem],
                              on monitor: Monitor, now: Date = Date()) throws -> Set<UUID> {
        let grant = offered.filter { mark in
            guard mark.monitor == monitor && (mark.until ?? .distantFuture) > now else { return false }
            switch reason {
            case .lost: return true
            case .review: return !mark.hidden
            case .tidy: return MarkReview.canTidy(mark)
            }
        }
        var staged = self
        for step in proposal.instructions {
            guard case .direct(let item) = step else { throw CancellationError() }
            switch item.action {
            case .answer: continue
            case .revise where reason != .tidy, .erase: break
            default: throw CancellationError()
            }
            try checkEdit(item.action, offered: grant, on: monitor, now: now, includeHidden: reason == .lost)
            switch item.action {
            case .revise(let edit):
                if let id = edit.textTarget, grant.contains(where: { $0.id == id && $0.shapeOnly }) {
                    continue
                }
                try staged.revise(edit, now: now)
            case .erase(let id):
                guard staged.visible.contains(where: { $0.id == id }) else { throw CancellationError() }
                staged.clear(id, now: now)
            default: throw CancellationError()
            }
        }
        let latest = Dictionary(uniqueKeysWithValues: staged.visible.map { ($0.id, $0) })
        var updated = Set<UUID>()
        for before in visible where latest[before.id] != before {
            guard grant.contains(before) else { throw CancellationError() }
            if let after = latest[before.id] { updated.insert(after.revision) }
        }
        self = staged
        return updated
    }
}
