import Foundation

/// A complete app name at the start of an admitted, still live utterance.
/// Neither a preview nor an unconstrained model string can select an app.
struct LiveOpening: Sendable {
    let prefix: String
    let name: String

    private static let lead = #"(?:(?:ok|好的?|声帆|请|麻烦|你|能不能|帮忙|帮我|给我|先|现在|直接)[,， ]*){0,12}(?:打开|启动|切换到|切到|open\s+)\s*(?:一下|一个|我的|默认的|默认)?\s*"#
    private static let links = #"(?:然后再|接下来|然后|并且|接着|之后|顺便|再|并)"#
    private static let breaks = CharacterSet(charactersIn: " ，,。！!、；;")
    private static let partialVerb = #"(?:搜|搜索|搜一|搜索一|搜索一下|搜一下|查|查找|查一下|点击|点开|输入|打开|选择)"#
    private static let search = #"(?:搜索|搜一搜|搜|查找|查一下|查一查|上网查)"#

    static func match(_ words: String, names: Set<String>) -> LiveOpening? {
        guard !names.isEmpty, (3...160).contains(words.count), !words.contains(where: \.isNewline),
              !LocalIntent.isAsideOrRefusal(words), !Boundary.sensitive(words),
              !words.hasAny(["？", "?", "别", "不要", "取消", "改成", "改为", "不对", "算了", "如果", "假设", "比如", "举例"]),
              let parts = words.trimmed.captures("(" + lead + #"([A-Za-z0-9\p{Han} ]{1,40}?))(?:吧|呀|啊)?\s*[,，。！!、；;]?\s*("#
                + links + #"?\s*(?:帮我|给我)?"# + partialVerb + "?)?"),
              names.contains(parts[2].normalized), Boundary.permitsAppName(parts[2]) else { return nil }
        return LiveOpening(prefix: parts[1].trimmed, name: parts[2].trimmed)
    }

    static func leadingApp(_ words:String, names:Set<String>) -> (LiveOpening,Bool)? {
        guard !names.isEmpty, !words.contains(where:\.isNewline), words.count <= 600,
              !Boundary.sensitive(words), !LocalIntent.isAsideOrRefusal(words),
              !words.hasAny(["取消","算了","改成","改为","换成","不对","不要","别","如果","假设","比如","举例"]) else { return nil }
        let first = words.captures(#"(.{2,}?)\s*[,，。；;]?\s*(?:然后|并且|接着|之后|接下来|顺便).*"#)?[1].trimmed ?? words.trimmed
        guard let app = match(first,names:names) else { return nil }
        let rest = remainder(in:words,after:app.prefix) ?? ""
        return (app,!unfinished(rest))
    }

    /// Select only an application. No provisional transcript is used
    /// as a URL, query, key sequence or executable path.
    static func desktop(_ words: String, names: Set<String>) -> (app: LiveOpening, needsScreen: Bool)? {
        guard (2...600).contains(words.count), !words.contains(where:\.isNewline),
              !LocalIntent.isAsideOrRefusal(words), !Boundary.sensitive(words),
              !words.hasAny(["取消","算了","改成","改为","换成","不对","不要","别","如果","假设","比如","举例"])
        else { return nil }
        // Keep a leading “然后” with the command. Only a connector after
        // the verb can separate its subject from the next instruction.
        if let app = leadingApp(words,names:names) { return app }
        let first = words.captures(#"(.{2,}?)\s*[,，。；;]?\s*(?:然后|并且|接着|之后|接下来|顺便).*"#)?[1].trimmed ?? words.trimmed
        guard let clause = BrowserClause(first) ?? BrowserClause(words) else { return nil }
        let name = (clause.browser ?? .system).name
        guard names.contains(name.normalized) else { return nil }
        return (LiveOpening(prefix:first,name:name),true)
    }

    /// On a bare desktop the quick text tool may identify a named app
    /// outside the alias list. Keep the rest of a multi-step request.
    static func namedDestination(_ words:String) -> (name:String, more:Bool)? {
        guard (3...600).contains(words.count), !Boundary.sensitive(words),
              !LocalIntent.isAsideOrRefusal(words), !ConversationCue.hasReplacement(words),
              !words.hasAny(["假设","比如","如果","不要","不用","取消","？","?","别","刚才","文件","这个","那个","第一个","结果","页面","网址","链接","上次","之前","桌面","图标","程序坞","菜单","按钮","窗口"]),
              let parts = words.trimmed.captures(lead + #"([A-Za-z0-9\p{Han} ]{1,40}?)(?:[,， ]*("# + links + #".+))?[。！!]*"#),
              Boundary.permitsAppName(parts[1]) else { return nil }
        return (parts[1].trimmed, !parts[2].isEmpty)
    }

    /// The original launch already has a receipt. Only its own browser
    /// continuation is eligible for a second, text-only tool selection.
    func followsWithSearch(_ goal: String) -> Bool {
        guard let browser = BrowserSearch.Browser.exactName(name) else { return false }
        if BrowserClause(goal)?.browser == browser { return true }
        guard let rest = Self.remainder(in: goal, after: prefix), !rest.isEmpty else { return false }
        return rest.normalized.captures(Self.links + #"?(?:帮我|给我|去|请){0,3}"# + Self.search + #".+"#) != nil
    }

    static func remainder(in words: String, after prefix: String) -> String? {
        guard words.hasPrefix(prefix) else { return nil }
        return String(words.dropFirst(prefix.count)).trimmingCharacters(in: breaks)
    }

    static func unfinished(_ clause: String) -> Bool {
        let rest = clause.normalized.trimmingCharacters(in: breaks)
        return rest.isEmpty || ScreenReference.isIncomplete(rest) ||
            rest.captures(links + #"?(?:帮我|给我|去|请){0,2}"# + partialVerb + "?") != nil
    }
}
