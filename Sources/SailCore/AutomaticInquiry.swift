import Foundation

/// Compatibility with older JSON planners and delayed tool results.
/// The caller selects this behavior from the actual drive mode.
enum AutomaticInquiry {
    // The operator can deliberately make an interview or a manual step
    // part of the task. A model's question never opts the operator in.
    static func explicitlyRequested(in goal: String) -> Bool {
        let words = RequestContinuity.latest(goal)
        let key = words.normalized
        guard key.hasAny(["先问我","前问我","等我","askmefirst","waitforme"]),
              !key.hasAny(["不用","不需要","别问","不要","别等","无需","不必","dont","don't","don’t"]),
              !LiveRevision.literal(words), !LocalIntent.isAsideOrRefusal(words) else { return false }
        return true
    }

    static func requested(by item: PlanItem) -> Bool {
        switch item.action {
        case .ask, .verifyIntent, .handoff:
            return true
        case .answer(let text) where item.replyPin == nil:
            // A normal answer may quote a question. Only intercept a
            // request for input addressed back to the operator.
            let reply = text.trimmed
            return (reply.hasSuffix("？") || reply.hasSuffix("?")) &&
                reply.hasAny(["你是","您是","你想","您想","你要","您要","您说的","你说的","是否","需要我",
                              "要我","可以吗","要继续","确认","请问","请告诉","do you want","shall i","should i"])
        default: return false
        }
    }
}
