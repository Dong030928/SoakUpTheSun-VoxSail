import Foundation

public enum LocalVoiceMode: String, CaseIterable, Sendable, Codable, Identifiable {
    case system, fast, paired
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .system: return "系统听写"
        case .fast: return "本机流式识别"
        case .paired: return "双重核对"
        }
    }
}

/// Only the two final transcripts participate. Never combine half a sentence
/// from one engine with half from another, or infer a missing wake word.
public enum VoiceAgreement: Equatable, Sendable {
    case accept(String)
    case review([String])
    case ignore

    public static func compare(_ primary: String, _ second: String, policy: ListeningPolicy, style: ListenStyle) -> Self
    {
        if style == .dictation { return primary.trimmed.isEmpty ? .ignore : .accept(primary) }
        let a = policy.route(Utterance(primary), style: style)?.words
        let b = policy.route(Utterance(second), style: style)?.words
        if let a, ConversationCue.recognize(a) == .stop || TaskChange.parse(a) == .stop { return .accept(primary) }
        if let b, ConversationCue.recognize(b) == .stop || TaskChange.parse(b) == .stop { return .accept(second) }
        if style == .continuous, a == nil || b == nil { return .ignore }
        let choices = [a, b].compactMap { $0?.trimmed.nilIfEmpty }
        guard let a, let b else { return choices.isEmpty ? .ignore : .review(choices) }
        let left = ConversationCue.recognize(a)
        let right = ConversationCue.recognize(b)
        if left != nil || right != nil {
            // Even synonyms of approval never authorize an action on disagreement.
            guard left == right,
                a.normalized.trimmingCharacters(in: SpeechLexicon.edge)
                    == b.normalized.trimmingCharacters(in: SpeechLexicon.edge)
            else { return .review(choices) }
            return .accept(primary)
        }
        let formA = SpokenForm(a)
        let formB = SpokenForm(b)
        if formA != nil || formB != nil {
            return formA == formB ? .accept(primary) : .review(choices)
        }
        if SpokenForm.needsReview(a) || SpokenForm.needsReview(b) {
            return .review(a == b ? [a] : choices)
        }
        let changeA = TaskChange.parse(a, spoken: true)
        let changeB = TaskChange.parse(b, spoken: true)
        if changeA != nil || changeB != nil {
            guard case .begin(let first) = changeA, case .begin(let next) = changeB,
                let plan = try? Commands.parse(first), !plan.isEmpty, plan == (try? Commands.parse(next))
            else { return .review(a == b ? [a] : choices) }
            return .accept(primary)
        }
        if let task = TaskReference.parse(a), task == TaskReference.parse(b) { return .accept(primary) }
        if TaskReference.confirmsContinuation(a, of: b) { return .accept(second) }
        if TaskReference.confirmsContinuation(b, of: a) { return .accept(primary) }
        if TaskReference.parse(a) != nil || TaskReference.parse(b) != nil
            || TaskReference.unfinishedRevision(a) || TaskReference.unfinishedRevision(b)
        {
            return .review(a == b ? [a] : choices)
        }
        // Even identical words can be a shared recognition error. Free-form
        // requests are reviewed before they can reach a model or an open question.
        if let first = try? Commands.parse(a), let other = try? Commands.parse(b), !first.isEmpty && first == other {
            return .accept(primary)
        }
        return .review(a == b ? [a] : choices)
    }
}
