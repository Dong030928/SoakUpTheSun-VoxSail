import Foundation

/// A single concrete tool chosen by the visual model for an addressed
/// partial utterance. This is not a general permission to run a draft.
public struct VisualOpening: Sendable {
    let request: UUID
    public let words: String
    let first: Instruction
    private let label: String?

    init?(_ words: String, first: Instruction, request: UUID) {
        let target = words.trimmed.replacingOccurrences(
            of: #"^(?:好的?[，, ]*|请|麻烦|你|帮我|给我|先|现在|然后){1,6}"#,
            with:"", options:.regularExpression)
        guard (2...160).contains(words.count), !ScreenReference.isIncomplete(words),
              !ScreenReference.needsScreen(words), !LocalIntent.isAsideOrRefusal(words),
              !Boundary.sensitive(words), !target.hasAny(["？","?","别","不要","不对","取消","如果","假设","比如","举例","然后","并且"]),
              let commands = try? Commands.parse(target), commands.count == 1,
              let asked = commands.first else { return nil }
        var label: String?
        switch (asked, first) {
        case (.direct(let user),.direct(let model)):
            guard !model.needsPermission, user.action == model.action else { return nil }
            switch user.action {
            case .scroll, .hover, .click: break
            default: return nil
            }
        case (.locate(let target,.click(let press,let keys)),.locate(let name,.click(let style,let modifiers))):
            guard keys.isEmpty, modifiers.isEmpty, press == style,
                  target.utf8.elementsEqual(name.utf8) else { return nil }
            label = target
        case (.locate(let target,.click(let press,let keys)),.direct(let model)):
            guard keys.isEmpty, !model.needsPermission, case .click(_,let style) = model.action, press == style else { return nil }
            label = target
        case (.locate(let target,.hover),.direct(let model)):
            guard !model.needsPermission, case .hover = model.action else { return nil }
            label = target
        default: return nil
        }
        if let label {
            guard (1...64).contains(label.count), !label.hasAny(["那个","这个","上面那个","下一个","第一个","刚才的"]) else { return nil }
        }
        self.label = label
        self.first = first
        self.request = request
        self.words = words
    }

    @MainActor func verify(_ proposal: Proposal, scene: Snapshot) throws {
        let rejected = SailError("说话时看到的目标已变化，未执行提前操作。")
        guard !proposal.sequence, proposal.after == .observe, proposal.instructions.count == 1,
              let issued = proposal.instructions.first, StepStream.matches(first,issued) else { throw rejected }
        if let label {
            let matches = scene.words.filter { $0.text.normalized == label.normalized }
            guard matches.count == 1, let target = matches.first, !target.requiresReview else { throw rejected }
            if case .direct(let item) = first, let point = item.action.point {
                guard target.area.valid, target.area.contains(point) else { throw rejected }
            }
        }
    }
}
