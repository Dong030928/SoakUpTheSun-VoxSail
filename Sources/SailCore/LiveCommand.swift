import Foundation

/// A whole, admitted request that can be fulfilled by one native operation.
/// The recognizer can only choose an existing capability. It cannot construct
/// arbitrary keys, URLs or text to paste into a window.
package struct LiveCommand {
    package enum State { case unavailable, listening, revising, separated, ready }
    let instruction: Instruction
    let requiredBrowser: BrowserSearch.Browser?

    private static let tabs: [String:BrowserNavigation] = [
        "新建标签页": .newTab, "打开新标签页": .newTab, "新建一个标签页": .newTab,
        "下一个标签页": .next, "切换到下一个标签页": .next, "切到下一个标签页": .next,
        "上一个标签页": .previous, "切换到上一个标签页": .previous, "切到上一个标签页": .previous,
        "聚焦地址栏": .address, "选中地址栏": .address, "打开地址栏": .address,
        "打开页内查找": .find, "打开页面查找": .find
    ]

    static func navigation(_ words: String) -> BrowserNavigation? {
        guard let command = standalone(words) else { return nil }
        return tabs[command.normalized]
    }

    private static func standalone(_ words: String) -> String? {
        words.captures(#"(?:请|麻烦|帮我|请帮我|麻烦帮我)?\s*([^，,。！!、；;]+?)(?:吧)?[。！! ]*"#)?[1]
    }

    // Only native, fully specified navigation has no payload left to grow.
    // Ask this both when reserving a step and immediately before sending it.
    func canDispatch(_ state: State, unresolved: Bool) -> Bool {
        switch state {
        case .unavailable, .revising: return false
        case .ready: return !unresolved
        case .listening where unresolved: return false
        case .listening, .separated:
            guard case .direct(let step) = instruction else { return false }
            switch step.action {
            case .scroll: return true
            case .key:
                guard let operation = step.browserNavigation else { return false }
                return [.address, .find, .previous, .next, .newTab].contains(operation)
            default: return false
            }
        }
    }

    @MainActor
    static func resolve(_ words: String, in window: BrowserChecking, previous: BrowserSearch.Browser?,
                        provider: BrowserSearch.Provider, afterOpening: Bool) -> Self? {
        guard (2...180).contains(words.count), !words.contains(where: \.isNewline),
              !Boundary.sensitive(words), !LocalIntent.isAsideOrRefusal(words),
              !ConversationCue.hasReplacement(words), !words.hasAny(["如果", "比如", "例如", "假设", "能不能", "?", "？"])
        else { return nil }

        if let clause = BrowserClause(words) {
            // Only the configured provider may receive a literal query.
            // Preserve page scope, quoted text and further instructions for
            // the visual planner, even when a browser was just launched.
            let term = clause.query.normalized
            guard !term.hasAny(["站内", "页内", "网页里", "网页中", "页面中", "应用里", "里面", "搜索栏",
                                "并把", "并将", "并在", "并找", "再把", "再将", "再在", "再找", "再看",
                                "帮我", "帮忙", "找到", "选择", "标记", "圈出", "切换", "改一下", "还是算了"]),
                  !BrowserSearch.Provider.allCases.contains(where: { $0 != provider && $0.named(in:term) })
            else { return nil }
            let inherited = previous.flatMap { window.browserIsFrontmost($0) ? $0 : nil }
            if afterOpening, inherited == nil || (clause.browser != nil && clause.browser != inherited) { return nil }
            let desktop = clause.browser == nil && previous == nil && window.desktopLaunchNames?.contains("浏览器") == true
            let implied: BrowserSearch.Browser? = desktop ? .system : inherited
            guard let request = clause.request(using:implied,provider:provider),
                  let instruction = LocalIntent.search(request).instruction else { return nil }
            return Self(instruction:instruction, requiredBrowser:clause.browser == nil || afterOpening ? inherited : nil)
        }
        guard !afterOpening, let command = standalone(words)
        else { return nil }
        if let operation = tabs[command.normalized],
           let browser = BrowserSearch.Browser.allCases.first(where: { window.browserIsFrontmost($0) }),
           let key = try? Chord(operation.shortcut) {
            var step = PlanItem(.key(key))
            step.browserNavigation = operation
            return Self(instruction:.direct(step), requiredBrowser:browser)
        }
        guard command.hasAny(["滚", "滑", "翻", "scroll"]),
              let steps = try? Commands.parse(command), steps.count == 1,
              case .direct(let step) = steps[0], case .scroll(let lines,nil) = step.action,
              (1...100).contains(abs(lines)), window.desktopLaunchNames == nil else { return nil }
        return Self(instruction:steps[0], requiredBrowser:nil)
    }
}
