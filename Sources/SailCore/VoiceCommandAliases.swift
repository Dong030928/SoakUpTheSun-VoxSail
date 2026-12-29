import Foundation

/// User-entered phrases only. They are never recognition hints or prompt data.
/// Keep these two controls separate from the grammar for accepting a step.
public struct VoiceCommandAliases: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case stop, finish }

    package struct Entry: Identifiable, Codable, Equatable, Sendable {
        package let phrase: String
        package let action: Action
        package var id: String { key(phrase) }

        package func conflicts(with wake: String) -> Bool {
            let word = wake.trimmed.normalized
            guard !word.isEmpty else { return false }
            let text = phrase.normalized
            return ["", "你好", "嗨", "嘿", "hey"].contains { text.hasPrefix($0 + word) }
        }
    }

    package private(set) var entries: [Entry] = []
    public init() {}

    // Invalid saved phrases must not enable a command or invalidate the rest
    // of the application's preferences. A changed wake word is checked at use.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let saved = try? container.decode([Entry].self) else { return }
        for item in saved { try? register(item.phrase,action:item.action,wake:"",restoring:true) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(entries)
    }

    private static func key(_ text: String) -> String {
        text.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .split(separator:" ").joined(separator:" ")
    }

    package mutating func add(_ raw: String, action: Action, wake: String) throws {
        try register(raw,action:action,wake:wake,restoring:false)
    }

    private mutating func register(_ raw:String, action:Action, wake:String, restoring:Bool) throws {
        let text = raw.trimmed
        let compact = text.normalized
        guard (3...24).contains(compact.count), text.utf8.count <= 100,
              text.allSatisfy({ $0.isLetter || $0 == " " }), !Boundary.sensitive(text) else {
            throw SailError("请输入 3 到 24 个字或字母，可用空格分词。")
        }
        let entry = Entry(phrase:text, action:action)
        guard !entry.conflicts(with:wake) else { throw SailError("短语不能以当前唤醒词开头。") }
        guard !entries.contains(where:{ $0.phrase.normalized == compact }) else {
            throw SailError("这条短语已添加。要改变作用，请先移除。")
        }
        // Do not shadow a built-in cue, task switch, executable local command
        // or common acknowledgement. Validate once, never while streaming.
        let reserved = ["确认","同意","批准","执行","继续","下一步","下一项","发送","提交","删除",
                        "打开","点击","输入","搜索","然后","confirm","approve","continue","resume"]
        let replies = ["好","是","对","行","可以","没问题","没错","当然","嗯","yes","okay","sure","goahead","alright"]
        var root = compact
        while let last = root.last, "呀啊啦吧哦呢的嘛".contains(last) { root.removeLast() }
        // A phrase accepted before the introduction of the speech classifier
        // may look incomplete in isolation. Loading a user's explicit stop or
        // finish shortcut must not silently rewrite their preferences.
        let allowed: Bool
        switch SpeechAct(text) {
        case .control, .returning, .change: allowed = false
        case .request: allowed = true
        default: allowed = restoring
        }
        // Only phrases of three characters or more could ever be saved.
        // Earlier releases reserved these spellings before custom commands.
        let reservedClosing = ["可以了", "没事了", "就这样", "就这样吧", "好了谢谢", "可以了谢谢"]
        let savedClosing = restoring && !reservedClosing.contains(compact) && SpeechLexicon.isClosing(compact)
        let held = HeldDirective.recognize(text)
        let sameFinish = action == .finish && SpeechLexicon.explicitClosings.contains(compact)
        guard !root.isEmpty, !replies.contains(root), !root.allSatisfy({ "好是行对嗯".contains($0) }),
              !compact.hasAny(reserved),
              allowed, held == nil || (held == .finish && (sameFinish || savedClosing)),
              SpokenStepReview.answer(text) == nil, SpokenContext.shortControl(text) == nil,
              (try? Commands.parse(text)) == nil else {
            throw SailError("这句话像已有指令或确认用语。请换一条专用短语。")
        }
        entries.append(entry)
    }

    package mutating func remove(_ entry: Entry) {
        entries.removeAll { $0 == entry }
    }

    /// Supply the final utterance after wake-word routing. Accept sentence
    /// terminators, but never strip quotes, questions or internal punctuation.
    private func entry(for phrase: Utterance) -> Entry? {
        guard phrase.final, !entries.isEmpty, phrase.words.utf8.count <= 128,
              !phrase.words.contains(where:\.isNewline) else { return nil }
        var text = phrase.words.trimmed
        while let end = text.last, "。.!！".contains(end) { text.removeLast() }
        let id = Self.key(text)
        return entries.first { $0.id == id }
    }

    public func action(for phrase: Utterance, wake: String) -> Action? {
        guard let item = entry(for:phrase), !item.conflicts(with:wake) else { return nil }
        return item.action
    }

    // If a later wake-word change shadows an alias, never send only its
    // remaining suffix to the planner or use it as a pending answer.
    private func matched(_ raw: Utterance, after routing: Utterance) -> Entry? {
        if raw.words != routing.words, let original = entry(for:raw) { return original }
        return entry(for:routing)
    }

    package enum Result: Equatable, Sendable {
        case words(Utterance)
        case control(Action)
    }

    package func route(_ voice: Utterance, policy: ListeningPolicy, style: ListenStyle) -> Result? {
        guard let phrase = policy.route(voice,style:style) else { return nil }
        if style != .dictation, let item = matched(voice,after:phrase) {
            guard !item.conflicts(with:policy.wake) else { return nil }
            return .control(item.action)
        }
        return .words(phrase)
    }

    /// Free-form language usually needs manual review in paired recognition.
    /// Two matching terminal controls can be handled locally without turning
    /// a disagreement into permission to start, resume or confirm anything.
    package func compare(_ first: String, _ second: String, policy: ListeningPolicy, style: ListenStyle) -> VoiceAgreement {
        if !entries.isEmpty, style != .dictation {
            let one = Utterance(first), two = Utterance(second)
            let a = policy.route(one,style:style)
            let b = policy.route(two,style:style)
            let left = a.flatMap { matched(one,after:$0) }
            let right = b.flatMap { matched(two,after:$0) }
            if left != nil || right != nil {
                if let left, left == right, !left.conflicts(with:policy.wake) { return .accept(first) }
                let other = left == nil ? a : b
                guard let other, ConversationCue.recognize(other.words) == .stop || TaskChange.parse(other.words) == .stop
                else { return .ignore }
            }
        }
        return VoiceAgreement.compare(first,second,policy:policy,style:style)
    }
}
