import Foundation

/// One tentative association for the current turn. No snapshot, browser, or
/// input surface is accessible here. A suggestion only becomes reusable when
/// the complete utterance AND the entire task snapshot still agree.
@MainActor public final class VoiceAssociation {
    private var delay: Task<Void, Never>?
    private var pending: Task<SpokenOffer?, Never>?
    private var identity: ObjectIdentifier?
    private var candidate = ""
    private var memory: UInt64 = 0
    private var revision = UUID()

    public init() {}
    public func reset() {
        revision = UUID()
        delay?.cancel()
        delay = nil
        pending?.cancel()
        pending = nil
        identity = nil
        candidate = ""
    }

    public func prepare(_ words:String, context:SpokenContext, planner:ModelPlanner) {
        guard planner.settings.controlledTransport, context.hasTargets, context.immediateRequest(words) == nil else { return }
        delay?.cancel()
        let key = revision
        delay = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.milliseconds(125)) } catch { return }
            guard let self, key == revision, !Task.isCancelled else { return }
            // One local server. Do not interrupt a running inference whenever
            // the recognizer emits another syllable.
            if let earlier = pending {
                if planner.isPrivateSession { earlier.cancel() }
                else { _ = await earlier.value }
            }
            guard key == revision, !Task.isCancelled else { return }
            identity = ObjectIdentifier(planner)
            candidate = Self.key(words)
            memory = planner.memory.revision
            pending = Task { @MainActor in try? await planner.relate(words,to:context) }
        }
    }

    public func finish(_ words:String, context:SpokenContext, planner:ModelPlanner, correcting:Bool = false) async throws -> SpokenOffer {
        delay?.cancel()
        delay = nil
        let key = revision
        if !correcting, candidate == Self.key(words), planner.memory.revision == memory,
           let pending, let result = await pending.value,
           identity == ObjectIdentifier(planner), result.context == context, key == revision,
           Self.key(result.words) == Self.key(words) {
            try Task.checkCancellation()
            self.pending = nil
            var offer = context.offer(words,result.intent,result.slot)
            offer.invalidRoute = result.invalidRoute
            return offer
        }
        try Task.checkCancellation()
        guard key == revision else { throw CancellationError() }
        pending?.cancel()
        pending = nil
        let result = try await planner.relate(words, to: context, correcting: correcting)
        try Task.checkCancellation()
        guard key == revision else { throw CancellationError() }
        return result
    }

    nonisolated static func key(_ line:String) -> String {
        LiveRevision.literal(line) ? line.trimmed : line.trimmed.trimmingCharacters(in:CharacterSet(charactersIn:"，,。.!！"))
    }
}

/// The microphone owns the next preview. After a handoff the association
/// belongs to that request until it finishes or an actual replacement,
/// takeover, correction, stop or disconnect revokes it.
@MainActor public final class VoiceHandoffs {
    public struct Request {
        public let id = UUID()
        public let turn: Int
        public let words: String
        public let policy: NavigationPolicy
        package let renewed: Bool
        public let association: VoiceAssociation
    }

    public private(set) var preview = VoiceAssociation()
    public private(set) var active: Request?

    /// A late verdict can outlive the executing task. This ephemeral record
    /// is only negative evidence: it cannot grant an action or revive a task.
    private struct Closed {
        let task:UUID
        let turn:Int
        let words:String
        let issued:TimeInterval?
        let finished:TimeInterval
    }
    private var closed: Closed?
    package func finish(task:UUID, turn:Int, words:String, issued:TimeInterval?,
                        now:TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard turn > 0, now.isFinite, !words.trimmed.isEmpty else { closed = nil; return }
        closed = Closed(task:task,turn:turn,words:words,
                        issued:issued.flatMap { $0.isFinite && $0 <= now ? $0 : nil },finished:now)
    }

    package func forgetClosed() { closed = nil }

    package func coveredByClosed(_ words:String, task:UUID?, correcting:Bool, turn:Int, onset:TimeInterval?,
                                 now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let last = closed else { return false }
        guard last.task == task, now >= last.finished, now - last.finished <= 12 else {
            closed = nil
            return false
        }
        guard !correcting, turn > 0, Self.equivalent(words,last.words) else { return false }
        if turn <= last.turn { return true }
        guard let onset, onset.isFinite, let issued = last.issued else { return false }
        return onset <= issued
    }

    public init() {}
    public func discardPreview() { preview.reset() }
    public func cancel() {
        active?.association.reset()
        active = nil
    }

    public func begin(turn: Int, words: String, policy: NavigationPolicy, renewed: Bool = false) -> Request {
        cancel()
        let request = Request(turn:turn, words:words, policy:policy, renewed:renewed, association:preview)
        preview = VoiceAssociation()
        active = request
        return request
    }

    package enum Arrival: Equatable { case independent, waiting, renewed }

    /// Compare *when the words were spoken*, not when their transcript
    /// arrived. The audio clock is approximate. Lack of timing information
    /// cannot establish permission to repeat a delivered control.
    package func arrival(_ words: String, correcting: Bool, turn: Int, onset: TimeInterval?,
                         running: String?, runningTurn: Int?, issued: TimeInterval?) -> Arrival {
        guard !correcting, !words.trimmed.isEmpty,
              repeats(words,correcting:false,running:running) else { return .independent }
        if let active {
            // Association is in flight. It has not submitted an action yet.
            // Replacing it with a duplicate lookup can starve the executor.
            return turn > 0 && active.turn > 0 ? .waiting : .independent
        }
        guard let owner = runningTurn, turn > 0, owner > 0, running != nil else { return .independent }
        if turn < owner { return .waiting }
        if turn == owner { return .waiting }
        // Explicit, separate instructions must keep their own turn. A pure
        // reminder while the original request is still planning can join it.
        guard let issued else { return .waiting }
        guard let onset, onset.isFinite, issued.isFinite else { return .independent }
        if onset <= issued { return .waiting }
        // Only the actual same utterance can request an extra action; a
        // loose browser alias must go through ordinary task association.
        guard let running, VoiceAssociation.key(words).utf8.elementsEqual(VoiceAssociation.key(running).utf8)
        else { return .independent }
        return .renewed
    }

    /// Lexical candidate only. A match has no authority to suppress or
    /// repeat a control without the ownership and time checks above.
    public func repeats(_ words: String, correcting: Bool, running: String?) -> Bool {
        guard !correcting, let target = active?.words ?? running else { return false }
        return Self.equivalent(words,target)
    }
    private static func equivalent(_ words:String,_ target:String) -> Bool {
        let key = VoiceAssociation.key(words)
        if !key.isEmpty && key == VoiceAssociation.key(target) { return true }
        if let next = BrowserClause(words), let prior = BrowserClause(target) {
            return next.browser == prior.browser && next.query == prior.query
        }
        if let next = BrowserClause.opening(words), let prior = BrowserClause.opening(target) {
            return BrowserSearch.Browser.exactName(next) == BrowserSearch.Browser.exactName(prior)
        }
        return false
    }
}
