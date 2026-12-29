import Foundation

/// One ticket per press, never per recognizer callback. The microphone has
/// only one owner. Earlier decoders may finish after a subsequent key-down.
package struct HeldUtterances: Sendable {
    private struct Slot:Sendable {
        let id = UUID()
        let began:Date
        var result:Utterance?
    }
    private var slots = [Slot]()
    package init() {}
    package var isEmpty:Bool { slots.isEmpty }
    package var count:Int { slots.count }
    package mutating func reserve(at start:Date = Date()) -> UUID {
        let slot = Slot(began:start)
        slots.append(slot)
        return slot.id
    }
    package mutating func remove(_ id:UUID) -> Utterance? {
        guard let i = slots.firstIndex(where:{ $0.id == id }) else { return nil }
        slots.remove(at:i)
        return takeReady()
    }
    package mutating func accept(_ voice:Utterance, for id:UUID) -> Utterance? {
        guard voice.final, let i = slots.firstIndex(where:{ $0.id == id }), slots[i].result == nil else { return nil }
        var latest = voice
        latest.began = min(voice.began,slots[i].began)
        // A stop never queues behind a slow provider. Nor can a late
        // transcript undo it or be joined to the following press.
        if Self.isStop(voice.words) {
            slots.removeAll()
            return Utterance("停止",began:latest.began)
        }
        slots[i].result = latest
        return takeReady()
    }
    private mutating func takeReady() -> Utterance? {
        guard !slots.isEmpty, slots.allSatisfy({ $0.result != nil }) else { return nil }
        let entries = slots.compactMap(\.result)
        slots.removeAll()
        guard let first = entries.first else { return nil }
        if entries.count == 1 { return first }
        // One admission for overlapping turns. A second submission would
        // cancel the in-flight preparation of the first on the main actor.
        return Utterance(entries.map(\.words).joined(separator:"\n"),began:first.began)
    }

    package static func isStop(_ raw: String) -> Bool {
        switch HeldDirective.recognize(raw) {
        case .stop, .withdraw: true
        case .finish, nil: false
        }
    }

    package static func isDone(_ raw: String) -> Bool { HeldDirective.recognize(raw) == .finish }
}

/// A withdrawal invalidates outstanding press tickets just like an emergency
/// stop. A courtesy closing has to wait for the entire group of presses.
enum HeldDirective: Equatable {
    case stop, withdraw, finish

    static func recognize(_ raw: String) -> Self? {
        switch SpeechLexicon.ending(raw) {
        case .emergency, .call, .task: return .stop
        case .withdraw: return .withdraw
        case nil: break
        }
        guard raw.utf8.count <= 256, !raw.contains(where: \.isNewline),
              raw.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace ||
                                SpeechLexicon.separators.contains($0) || "？?".contains($0) }) else { return nil }
        var phrase = raw.filter { $0.isLetter || $0.isNumber }
        if SpeechLexicon.isClosing(phrase) { return .finish }
        while let particle = phrase.last, particle == "了" || SpeechLexicon.particles.contains(particle) {
            phrase.removeLast()
        }
        return SpeechLexicon.pressControl(phrase)
    }
}
