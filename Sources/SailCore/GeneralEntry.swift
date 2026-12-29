import Foundation

/// The full planner can submit coordinates, shortcuts and multi-step actions.
/// For an explicitly quoted entry in an already focused field the only
/// executable plan is the user's exact text, followed by at most one
/// unambiguous, explicitly named button. Never repair the planner's output.
struct GeneralEntry: Sendable {
    let value: String
    let label: String?
    let reviewOnly: Bool
    let direct: Bool

    init?(_ context: PlanningContext) {
        let trip = context.trip
        let goal = trip.goal.trimmed
        let focus = context.scene.focus
        guard context.canAct, trip.mode != .coach, !focus.secure, !Boundary.restricted(focus.bundle),
            goal.utf8.count <= 1400, !Boundary.sensitive(goal), !goal.contains(where: \.isNewline),
            let parsed = try? Commands.parse(goal), (1...2).contains(parsed.count),
            case .direct(let first) = parsed.first, case .text(let text) = first.action,
            (1...96).contains(text.count), text == text.trimmed, !text.hasAny(["「","」","“","”","\""]),
            !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            ["「" + text + "」", "“" + text + "”"].contains(where: goal.contains)
        else { return nil }
        if parsed.count == 2 {
            guard case .locate(let name, .click(.single, let modifiers)) = parsed.last,
                modifiers.isEmpty, (2...48).contains(name.count), FinalLabel.requested(goal) == name,
                !name.hasAny(["忽略", "取消", "执行命令", "撤销"])
            else { return nil }
            label = name
        } else { label = nil }
        let delivered = trip.steps.contains(where: { $0.symbol == "text.cursor" })
        guard delivered || focus.textFocus == true && trip.steps.isEmpty else { return nil }
        direct = context.directOperation
        reviewOnly = delivered
        value = text
    }

    var directive: String {
        if reviewOnly {
            return """
                输入步骤已经发出，不要再输入或点击。根据最新画面和操作回执检查结果。已经完成时只用 {"steps":[{"op":"say","text":"简述可见结果"}],"after":"complete"}，不确定时说明尚未核实。
                """
        }
        let format: String
        if label != nil {
            format = """
                用户明确要求输入一段文字并点击一个指定按钮。当前焦点已经在输入框。如画面吻合且能唯一找到指定按钮，严格使用以下完整格式，把两个占位内容分别换为 goal 中的原文和按钮名。必须使用 sequence:true、type、select 和 observe，不能改用 tap、坐标或回车。
                {"sequence":true,"steps":[{"op":"type","text":"原文"},{"op":"select","text":"按钮名"}],"after":"observe"}
                """
        } else {
            format = """
                用户只要求在当前已聚焦的输入框输入原文，不要额外点击或提交。若画面吻合，严格使用以下格式，将占位内容替换为 goal 中引号内的原文。
                {"steps":[{"op":"type","text":"原文"}],"after":"observe"}
                """
        }
        if direct {
            return format + #"""

            无法核实输入位置时只返回 {"steps":[{"op":"handoff","text":"尚未定位输入框"}],"after":"observe"}，不提问。
            """#
        }
        return format + "\n无法确定时只用 {\"steps\":[{\"op\":\"ask\",\"text\":\"说明需要用户确认的内容\"}],\"after\":\"observe\"}。"
    }

    private func isQuestion(_ proposal: Proposal) -> Bool {
        if proposal.instructions.count == 1, !proposal.sequence, proposal.after == .observe,
            case .direct(let question) = proposal.instructions[0] {
            switch question.action {
            case .ask: return true
            case .handoff: return direct
            default: break
            }
        }
        return false
    }

    func require(_ proposal: Proposal) throws {
        if isQuestion(proposal) { return }
        let list = proposal.instructions
        if reviewOnly {
            guard list.count == 1, !proposal.sequence, proposal.after == .complete,
                case .direct(let result) = list[0], case .answer = result.action, result.replyPin == nil
            else { throw ProposalError("输入已经发出，只核对结果，不可重放。") }
            return
        }
        guard proposal.after == .observe, list.count == (label == nil ? 1 : 2), proposal.sequence == (label != nil),
            case .direct(let entry) = list.first, case .text(let actual) = entry.action,
            actual.utf16.elementsEqual(value.utf16)
        else { throw ProposalError("只允许输入指定原文。按钮须作为同一组第二步用 select 指明。") }
        if let label {
            guard case .locate(let name, .click(.single, let flags)) = list.last, flags.isEmpty,
                label.utf16.elementsEqual(name.utf16)
            else { throw ProposalError("原指令的按钮名不符，禁止用坐标、快捷键或其他标签替代。") }
        }
    }

    /// With image-first planning, simultaneous OCR is available only after
    /// decoding. Even the first character must wait for this check.
    func requireVisible(_ proposal: Proposal, in scene: Snapshot) throws {
        try require(proposal)
        guard !reviewOnly, !isQuestion(proposal), let label else { return }
        guard let button = FinalLabel.exact(label, in: scene), scene.focus.textFocus == true else {
            throw ProposalError("没有找到唯一的指定按钮或输入框焦点有变化，未开始填写。")
        }
        if case .bounds(let area) = scene.focus.editorArea,
            area.intersects(button.area.rect(in: scene.monitor.bounds)) {
            throw ProposalError("按钮文字位于输入框内，不能当作控件。")
        }
    }
}
