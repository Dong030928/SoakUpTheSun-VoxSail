import Foundation

/// A narrow constraint on a planner, never an evaluator of model-supplied
/// code or a source of permission. Only explicit positive instructions in
/// the user's own request can restrict the order of actions this way.
struct DraftRequest: Sendable {
    enum Step: Sendable, Equatable {
        case button(String)
        case enter

        var object: [String: String] {
            switch self {
            case .button(let label): return ["click": label]
            case .enter: return ["key": "return"]
            }
        }
        func matches(_ row: Fields) -> Bool {
            guard row.raw.count == 1 else { return false }
            switch self {
            case .button(let name): return row.raw["click"] as? String == name
            case .enter:
                guard let key = row.raw["key"] as? String else { return false }
                return ["return", "enter"].contains(key.lowercased())
            }
        }
    }

    let value: String
    let order: [Step]

    static func explicitReturn(_ text: String) -> Bool {
        let clause =
            text.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "。.!！"))
            .components(separatedBy: CharacterSet(charactersIn: "，,。；;")).last?.trimmed ?? ""
        return clause.captures(#"(?:再|然后|接着|之后|最后)?\s*(?:按下|按|敲击|敲)?\s*(?:回车键?|enter|return)(?:确认|确定)?"#) != nil
    }

    init?(_ goal: String, in scene: Snapshot) {
        guard goal.count <= 600, !goal.contains(where: \.isNewline),
            FinalLabel.requested(goal) != nil, !scene.focus.secure, !Boundary.restricted(scene.focus.bundle)
        else { return nil }
        let chunks = goal.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "。.!！"))
            .components(separatedBy: CharacterSet(charactersIn: "，,。；;")).map(\.trimmed)
        guard (2...12).contains(chunks.count), let first = chunks.first, !Boundary.sensitive(first),
            let literal = first.captures(#"(?:请|先|帮我|请帮我)?(?:在这里|在这页)?(?:写下|填入|填写|输入|写入|录入|记下|键入)\s*(.+)"#)?[1]
        else { return nil }
        let draft = literal.unquoted
        guard !draft.isEmpty, draft.count <= 256, draft != literal, !draft.hasSuffix("…"),
            !draft.hasAny(["「", "」", "“", "”", "\""])
        else { return nil }
        var buttons = Set<String>()
        var steps = [Step]()
        for (i, clause) in chunks.dropFirst().enumerated() {
            if i + 2 == chunks.count, Self.explicitReturn(clause) {
                steps.append(.enter)
                continue
            }
            guard !Boundary.sensitive(clause), let name = FinalLabel.requested(clause),
                name.normalized != draft.normalized,
                !name.allSatisfy(\.isNumber), buttons.insert(name.normalized).inserted,
                FinalLabel.exact(name, in: scene) != nil
            else { return nil }
            steps.append(.button(name))
        }
        value = draft
        order = steps
    }
}

/// Require a fresh match in this editor and match the entire ordered prefix
/// of the draft. A missing middle receipt cannot advance the user to submit.
/// No stale coordinates, implicit key substitutions or repeated steps.
struct DraftProgress: Sendable {
    let value: String
    let pressed: [String]
    let pending: [DraftRequest.Step]
    var remaining: String? {
        if case .button(let label) = pending.first { return label }
        return nil
    }
    init?(trip: Trip, scene: Snapshot, request: DraftRequest?) {
        guard let request, scene.focus.textFocus == true,
            let start = trip.steps.lastIndex(where: { $0.symbol == "text.cursor" }),
            trip.steps[start].label == "输入「" + request.value + "」",
            scene.focus.editorArea.containsDraft(request.value, on: scene.monitor, words: scene.words)
        else { return nil }
        let afterwards = trip.steps[(start + 1)...]
        guard afterwards.count < request.order.count else { return nil }
        var names = [String]()
        for (step, done) in zip(request.order, afterwards) {
            guard case .button(let name) = step,
                done.symbol == "cursorarrow.click", done.label == "点按「" + name + "」"
            else { return nil }
            names.append(name)
        }
        value = request.value
        pressed = names
        pending = Array(request.order.dropFirst(names.count))
    }
    var directive: String {
        let receipts = pressed.isEmpty ? "" : "已依次点击过 " + pressed.map(\.debugDescription).joined(separator: "、") + "。"
        let encoded = try? JSONSerialization.data(
            withJSONObject: ["steps": pending.map(\.object)], options: [.sortedKeys])
        let list = encoded.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return """
            已完成输入，原文仍在当前输入框中。\(receipts)严禁重复输入或点击已完成的按钮。
            这是用户原指令还未做的部分，必须按顺序核对。若画面符合且你确定可以继续，只返回下面这组剩余操作。按键不能用按钮替代。拿不准就用 ask 提问。
            \(list)
            """
    }
}
