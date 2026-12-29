import Foundation

/// The same microphone words may describe a command, name a control, or
/// belong to an existing task. This classification confers no permission.
enum SpeechAct: Equatable {
    case control(ConversationCue)
    case change(TaskChange)
    case returning(TaskReference)
    case undo, correction, interruption, refusal, mention, unfinished, literal, request

    init(_ raw: String) {
        if let cue = ConversationCue.recognize(raw) { self = .control(cue); return }
        if let change = TaskChange.parse(raw, spoken: true) { self = .change(change); return }
        if let target = TaskReference.parse(raw) { self = .returning(target); return }
        let key = raw.normalized.trimmingCharacters(in: SpeechLexicon.edge)
        if key == "撤销" { self = .undo; return }
        if let first = key.first, let last = key.last, QuoteScanner.pairs[first] == last,
           ConversationCue.recognize(String(key.dropFirst().dropLast())) != nil {
            self = .mention
            return
        }
        let syntax = SpeechSyntax(SpeechLexicon.controlSpelling(raw))
        if syntax.incompleteQuote || key.isEmpty || SpeechLexicon.dictation.contains(key) || key == "type" {
            self = .unfinished
        }
        else if syntax.reported { self = .mention }
        else if syntax.replacement && !LocalIntent.isAsideOrRefusal(raw) { self = .correction }
        else if syntax.negative { self = .refusal }
        else if syntax.brake != nil { self = .interruption }
        else if syntax.literal { self = .literal }
        else if LocalIntent.isAsideOrRefusal(raw) { self = .refusal }
        else { self = .request }
    }

    /// Only a normal request can borrow a provisional look. Overlay requests
    /// use their own local mark check, even if their spelling looks like a cue.
    var previewable: Bool {
        switch self {
        case .request, .control(.dismiss), .control(.recall): return true
        default: return false
        }
    }
}
