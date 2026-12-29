import Foundation

/// The independent transcript can prepare a task while the real-time model is still listening.
/// Only a complete, directed request can move ahead of the speech model.
/// A prefix can never deliver an action, a search string or an approval.
public enum SpokenLead {
    public enum Decision: Equatable, Sendable {
        case wait, ignore, direct(String)
    }

    static func cleaned(_ line: String) -> String {
        var text = line.trimmed
        if let head = text.range(of: #"^(?:OK|好的|好)[\s,，。]+"#,options:[.regularExpression,.caseInsensitive]) {
            text.removeSubrange(head)
        }
        return text.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    /// Partial edits can help choose an existing slot. They never authorize it.
    static func mayRevise(_ line: String) -> Bool {
        let text = line.normalized
        return (5...160).contains(text.count) && !LocalIntent.isAsideOrRefusal(line)
            && text.hasAny(["改成","改为","换成","切回","接着","回到","继续","返回","再加","补上","追加","还要","也写上","换为","改一下"])
    }

    public static func decide(_ line: String) -> Decision {
        if ConversationCue.recognize(line) == .stop { return .direct(line.trimmed) }
        let text = cleaned(line)
        guard (2...350).contains(text.count), !text.contains(where:\.isNewline) else { return .wait }
        let s = text.normalized.trimmingCharacters(in:.punctuationCharacters)
        switch SpeechAct(text) {
        case .control(.stop), .control(.pause), .returning: return .direct(text)
        case .refusal, .mention: return .ignore
        case .request, .literal: break
        default: return .wait
        }
        if s.hasAny(["听说","他说","她说","我说过","假如","假设","举例","打个比方","意思是","如果","你能不能解释","怎么","如何",
                     "我这就","我马上","我来帮","我帮你","我可以帮","我正在","不用了","先等等","不对"]) { return .wait }
        if ScreenReference.needsScreen(text) ||
            ScreenReference.isPosition(text) || ScreenReference.fragment(text) != nil ||
            DeviceDialogue().interpret(text) != nil { return .direct(text) }
        // Avoid guessing how a transcribed correction or quoted text was split.
        // Let the live model resolve it, or leave it for clarification.
        guard !s.hasAny(["不要","别","不需要","改成","改为","换成","例子","先不","再说","说完","是不是","能否告诉","行不行"]),
              !Boundary.sensitive(s) else { return .wait }
        if let list = try? Commands.parse(text), list.count == 1, case .direct(let item) = list[0] {
            switch item.action {
            case .launch(let name):
                if Boundary.permitsAppName(name), name.count <= 32, !name.hasAny(["吗","什么","应该","可能"]) { return .direct(text) }
            case .scroll: return .direct(text)
            default: break
            }
        }
        // A full browser request still goes through the grounded tool selector.
        // Never extract an address, type or submit partial speech here.
        let addressed = s.captures(#"(?:能不能|可以|能|请|请你|你|麻烦你|麻烦|现在|先|帮我|帮忙|给我){0,6}(?:打开|启动|切换到|切到|搜索|搜一下|上网|在网上|用|在|查一下|查查).+"#) != nil
        guard addressed,
              s.hasAny(["搜索","上网","网上","搜一","查一下","查查","检索","浏览器"]),
              !s.hasAny(["输入","填写","点击","按下","再把","登录","下载","安装","截图","密码","网址","账户","账号"])
        else { return .wait }
        return .direct(text)
    }
}
