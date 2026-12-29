import Foundation

/// A narrow grammar for finalized *commands*. Spoken dictation never enters
/// it. Punctuation between spoken clauses is optional, literal content isn't.
/// The selected drive mode applies only after all targets have been validated.
public struct SpokenForm: Equatable, Sendable {
    let open: String
    let value: String
    let finish: String
    public let replacement: Bool
    public let request: String

    public static let guidance = "没能分清正文和后续步骤。请分开说，或在指令框中用「」标出正文和按钮。"

    /// If a likely three-part voice request is ambiguous, never fall back to
    /// typing the rest of the sentence or forwarding it to another planner.
    public static func needsReview(_ utterance: String) -> Bool {
        guard utterance.utf8.count <= 12_000 else { return true }
        var raw = utterance.trimmed
        if case .begin(let next) = TaskChange.parse(raw) {
            raw = next
        } else if let head = ["换个任务", "换一个任务", "切换任务", "先换个任务"].first(where: raw.hasPrefix) {
            raw = String(raw.dropFirst(head.count)).trimmed
        }
        guard ["请点击", "请点按", "点击", "点按"].contains(where: raw.hasPrefix),
            !raw.hasAny(["「", "」", "“", "”", "\""]),
            let index = ["输入", "填入", "写入"].compactMap({ raw.range(of: $0)?.upperBound }).min()
        else { return false }
        let suffix = String(raw[index...])
        return suffix.hasAny(["点击", "点按", "然后", "接着", "再点", "最后", "按回车", "按下"]) && Self(raw) == nil
    }

    public init?(_ utterance: String) {
        guard !utterance.isEmpty, utterance.utf8.count <= 480, !utterance.contains(where: \.isNewline) else {
            return nil
        }
        let raw = utterance.trimmed
        var words = raw
        if case .begin(let next) = TaskChange.parse(raw) {
            words = next
        } else if let head = ["换个任务", "换一个任务", "切换任务", "先换个任务"].first(where: raw.hasPrefix) {
            // Speech recognition sometimes leaves no comma after the prefix.
            // The rest must still be the entire three-verb form below.
            words = String(raw.dropFirst(head.count)).trimmed
        }
        guard
            let g = words.captures(
                #"请?(?:点击|点按) *([\p{L}\p{N}]{2,16}?) *[，,、。]? *(?:然后|接着|再) *(?:输入|写入|填入) *([\p{L}\p{N}]{1,32}?) *[，,、。]? *(?:然后|接着|最后|再) *(?:点击|点按) *([\p{L}\p{N}]{2,16})[。.]?"#
            ),
            !Boundary.sensitive(words), g[1].normalized != g[3].normalized
        else { return nil }
        let modifiers = [
            "不", "不要", "别", "停下", "停止", "撤销", "取消", "结束任务", "修改为", "改成", "改为",
            "忽略", "再点", "点击", "点按", "输入", "写入", "填入", "按下", "回车", "换个任务", "然后", "接着", "最后",
            "如果", "除非", "或者", "否则", "是否", "怎么", "可以吗", "请问", "能否", "算了",
        ]
        for text in g.dropFirst() {
            guard !text.hasAny(modifiers), !text.hasSuffix("吗"), ConversationCue.recognize(text) == nil,
                TaskReference.parse(text) == nil
            else { return nil }
        }
        open = g[1]
        value = g[2]
        finish = g[3]
        replacement = raw != words
        request = words
    }

    /// Agreement concerns the three exact fields and the explicit switch.
    /// Variations in punctuation outside the fields don't change the payload.
    public static func == (a: Self, b: Self) -> Bool {
        a.open == b.open && a.value == b.value && a.finish == b.finish && a.replacement == b.replacement
    }

    public var steps: [Instruction] {
        [.locate(open, .click(.single, [])), .doAction(.text(value)), .locate(finish, .click(.single, []))]
    }

    /// Only available after the initial control has been received. The open
    /// step and its confirmation must never be part of a resumed edit.
    func remainingLiteral(in pending: [Instruction]) -> String? {
        guard pending == Array(steps.dropFirst()), !Boundary.sensitive(request) else { return nil }
        return "输入「" + value + "」，然后点击「" + finish + "」"
    }

    @MainActor func validate(
        _ item: PlanItem, remaining: Int, in image: Snapshot, on surface: WorkSurface,
        anchor: Focus?, entries: DraftFields, stationary: StationaryControl? = nil
    ) throws {
        let focus = image.focus
        guard !focus.secure, !Boundary.restricted(focus.bundle), focus.window != 0, focus.process > 0,
            anchor?.sameWindow(as: focus) == true
        else { throw SailError("口述的表单窗口已经改变，已停止。") }
        func button(_ label: String, _ point: Spot) -> Bool {
            guard let hit = FinalLabel.exact(label, in: image), item.target == label,
                hit.area.confirmsCenter(point) || stationary?.matches(hit, at: point, in: image) == true
            else {
                return false
            }
            if case .bounds(let field) = focus.editorArea, field.intersects(hit.area.rect(in: image.monitor.bounds)) {
                return false
            }
            return true
        }
        func caret(_ count: Int) -> Bool {
            guard let id = focus.field, !id.isEmpty, focus.textFocus == true,
                case .bounds(let field) = focus.editorArea, image.monitor.bounds.contains(field),
                let checker = surface as? any TextCursorChecking
            else { return false }
            return checker.insertionAtEnd(ofUTF16: count, in: focus)
        }
        switch (remaining, item.action) {
        case (3, .click(let point, .single)) where button(open, point): return
        case (2, .text(let content)) where value == content && caret(0): return
        case (1, .click(let point, .single))
        where button(finish, point) && entries.completeValue(in: focus) == value && caret(value.utf16.count):
            try entries.verifyAll(in: image)
        default: throw SailError("无法核对口述步骤的按钮、正文或光标，未执行下一步。")
        }
    }
}
