import Foundation

/// Handle a literal sequence of individually named number buttons. Never
/// extract an incidental number, or use a system key to stand in for a tap.
struct NumberButtons: Sendable {
    let order: [String]
    let issued: [String]
    var pending: ArraySlice<String> { order.dropFirst(issued.count) }
    var consistent: Bool { order.starts(with: issued) }
    init?(goal: String, labels: [WordBox], receipts: [String]) {
        guard goal.utf8.count <= 1800 else { return nil }
        let text = goal.normalized.trimmingCharacters(in: CharacterSet(charactersIn: "。！!."))
        guard
            !text.hasAny([
                "验证码", "口令", "密码", "安全码", "登录", "付款", "支付", "转账", "解锁", "验证", "pin码", "password", "passcode", "短信码",
            ]),
            let matches = text.captures(
                #"(?:请|请帮我|帮我)?(?:先)?(?:依次|逐个|按顺序|顺序)?(?:按下|点按|按|点|点击)(?:数字键|数字|按钮)?([0123456789零〇一二两三四五六七八九]{2,12})(?:(?:，|,|。|然后|再|之后|接着|并).*)?"#
            )
        else { return nil }
        let map = Dictionary(
            uniqueKeysWithValues: Array("零一二三四五六七八九").enumerated().map { ($0.element, String($0.offset)) })
        let digits = matches[1].map { value in value == "两" ? "2" : value == "〇" ? "0" : map[value] ?? String(value) }
        guard
            digits.allSatisfy({ value in
                let visible = labels.filter { $0.text.trimmed == value && $0.area.valid }
                return visible.count == 1 && visible[0].requiresReview == false
            })
        else { return nil }
        order = digits
        issued = receipts.compactMap { $0.captures(#"点按「([0-9])」"#)?[1] }
    }
    func check(_ plan: [Instruction]) throws {
        guard consistent else { throw ProposalError("数字按键和此前发出的步骤不一致，请先询问。") }
        for (i, step) in plan.enumerated() {
            guard case .direct(let item) = step else { throw ProposalError("按钮定位无效。") }
            let numeric = item.target?.count == 1 && item.target?.allSatisfy(\.isNumber) == true
            if i < pending.count {
                guard case .click(_, .single) = item.action, item.target == order[issued.count + i] else {
                    throw ProposalError("需按用户指定的顺序逐个点击可见数字按钮，不能写入输入框或更改顺序。")
                }
            } else if numeric {
                throw ProposalError("方案多按了数字。")
            }
        }
    }
}
