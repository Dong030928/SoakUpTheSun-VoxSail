import Foundation

/// Reconnection and device backoff are different from a fresh model request.
/// The local call generation is random and never comes from the provider.
@MainActor package struct CallTiming {
    private let id: UUID
    private let started: ContinuousClock.Instant
    private var pending: (LatencyStage, ContinuousClock.Instant)?
    private var ended = false

    package init(id: UUID) {
        self.id = id
        started = .now
        begin(.callLink)
    }

    package mutating func begin(_ stage: LatencyStage) {
        guard !ended, stage.belongsToCall, stage != .callEnd, pending?.0 != stage else { return }
        if let prior = pending { complete(prior.0, outcome: .superseded) }
        pending = (stage, .now)
        LatencyTrace.record(stage, outcome: .started, request: id)
    }

    package mutating func complete(_ stage: LatencyStage, outcome: LatencyOutcome = .ok) {
        guard let prior = pending, stage == prior.0 else { return }
        pending = nil
        LatencyTrace.record(stage, LatencyTrace.ms(since: prior.1), outcome: outcome, request: id)
    }

    package mutating func finish(_ outcome: LatencyOutcome) {
        guard !ended else { return }
        if let prior = pending { complete(prior.0, outcome: outcome == .ok ? .cancelled : outcome) }
        ended = true
        LatencyTrace.record(.callEnd, LatencyTrace.ms(since: started), outcome: outcome, request: id)
    }
}
