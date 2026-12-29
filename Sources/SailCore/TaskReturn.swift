import CryptoKit
import Foundation

/// Only an explicit leading phrase separates a replacement task from an
/// answer to a pending question. A quoted, embedded or negated phrase
/// stays intact. A change of task cannot double as approval.
public enum TaskChange: Equatable, Sendable {
    case begin(String)
    case incomplete
    case stop

    public static let hint = "请在「换个任务，」后说出新指令。确认、找回任务等操作请单独提出。"

    public static func parse(_ input: String, spoken: Bool = false) -> Self? {
        let raw = input.trimmed
        let heads = ["换个任务", "换一个任务", "切换任务", "新任务", "先换个任务", "插个任务", "先做另一件事"]
        guard raw.count <= 12000, let head = heads.first(where: raw.hasPrefix) else { return nil }
        let suffix = raw.dropFirst(head.count)
        guard let next = suffix.first else { return .incomplete }
        let punctuation = "，,。；;：:"
        if !next.isWhitespace && !punctuation.contains(next) {
            // A dictation model may omit the spoken boundary. Recognize
            // only one directed, counted scroll. This path must never
            // reinterpret a question, free-form text or a confirmation.
            guard spoken, raw.count <= 35, ["换个任务", "换一个任务", "先换个任务", "切换任务"].contains(head),
                let matched = String(suffix).captures(
                    #"((?:向|往)(?:上|下)(?:滚动|滑动)(?:[1-9]\d?|[一二三四五六七八九十两]{1,3})行)[。.]?"#),
                let steps = try? Commands.parse(matched[1]), steps.count == 1, case .direct(let item) = steps[0],
                case .scroll(let amount, nil) = item.action, (1...60).contains(abs(amount))
            else { return nil }
            return .begin(matched[1])
        }
        let goal = String(suffix.drop(while: { $0.isWhitespace || punctuation.contains($0) })).trimmed
        let cue = ConversationCue.recognize(goal)
        if cue == .stop { return .stop }
        guard !goal.isEmpty, cue == nil, TaskReference.parse(goal) == nil,
            !heads.contains(where: goal.hasPrefix)
        else { return .incomplete }
        return .begin(goal)
    }
}

/// A return request is a complete user command. A quotation, a question, or a negation
/// must never select an old task by accident.
public enum TaskReference: Hashable, Sendable {
    case first, previous
    case number(Int)
    /// A local lookup key for a user-chosen nickname. Never match model-
    /// supplied titles, notes, document text, or partial names.
    case named(Data)
    static func key(for name: String) -> TaskReference? {
        let key = name.trimmed.normalized
        guard (2...12).contains(key.count), name.trimmed.count <= 12,
            key.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }),
            !name.trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
            !Boundary.sensitive(key), ConversationCue.recognize(key) == nil,
            !key.hasAny(["然后", "不要", "别再", "不用", "停止", "确认", "返回", "切回", "继续", "发送", "提交", "删除", "改成", "改为", "任务"])
        else { return nil }
        return .named(Data(SHA256.hash(data: Data(key.utf8))))
    }

    private static let edges = CharacterSet(charactersIn: "。！!，,、.")
    private static let endings = [
        "从中断处继续", "从刚才的位置接着做", "从刚才的地方继续", "接着刚才的做", "接着上次继续", "继续执行", "继续完成", "接着做", "继续做", "继续",
    ]
    private static let similarSound = "从中段处继续"
    private static let fragments = Set(
        (endings + [similarSound]).flatMap({ phrase in
            (1..<phrase.count).map { String(phrase.prefix($0)) }
        }) + [similarSound]
    ).sorted { $0.count > $1.count }

    // One of two final transcripts may have a homophone in the courtesy
    // ending only. Require an independently complete, unambiguous command
    // on the other channel. Always pass that entire original channel through.
    static func confirmsContinuation(_ alternate: String, of canonical: String) -> Bool {
        guard alternate.utf8.count <= 220, canonical.utf8.count <= 220 else { return false }
        let good = "从中断处继续"
        let a = alternate.normalized.trimmingCharacters(in: edges)
        let b = canonical.normalized.trimmingCharacters(in: edges)
        guard a.hasSuffix(similarSound), b.hasSuffix(good),
            let target = parse(canonical)
        else { return false }
        let prefix = String(a.dropLast(similarSound.count)).trimmingCharacters(in: edges)
        return prefix == String(b.dropLast(good.count)).trimmingCharacters(in: edges)
            && parse(prefix) == target
    }

    /// A complete reference with a still-growing continuation may keep the
    /// candidate visible. This recognizer is never used to start a task.
    static func hint(_ text: String) -> Self? {
        guard text.utf8.count <= 220 else { return nil }
        if let command = parse(text) { return command }
        let words = text.normalized.trimmingCharacters(in: edges)
        for tail in fragments where words.hasSuffix(tail) {
            if let result = parse(String(words.dropLast(tail.count))) { return result }
        }
        return nil
    }

    public static func parse(_ text: String) -> Self? {
        guard text.utf8.count <= 220 else { return nil }
        let words = text.normalized.trimmingCharacters(in: edges)
        if let exact = single(words) { return exact }
        guard let new = revision(words) else { return nil }
        return single(new)
    }

    public static let clarification = "请单独说出最后要找回的任务，例如「返回第二个任务」。"

    // Do not fall through to a generic instruction or the answer to a
    // question when a return has been explicitly withdrawn. In particular
    // a fragment like “不对，确认” can never approve the current prompt.
    public static func unfinishedRevision(_ text: String) -> Bool {
        guard text.prefix(220).contains(where: { $0 == "不" || $0 == "错" || $0 == "误" }) else { return false }
        let prefix = String(text.prefix(220)).normalized.trimmingCharacters(in: edges)
        return revision(prefix) != nil && parse(text) == nil
    }

    /// Accept exactly two complete return commands and one explicit
    /// self-correction. Both sides go through the same whole-sentence
    /// grammar. Never turn a literal, a negation or a request for a side
    /// effect into a request to switch context.
    private static func revision(_ words: String) -> String? {
        guard words.hasAny(["不对", "说错了", "口误"]),
            let split = words.range(of: #"(?:不对|我?说错了|口误)"#, options: .regularExpression),
            single(String(words[..<split.lowerBound]).trimmingCharacters(in: edges)) != nil
        else { return nil }
        return String(words[split.upperBound...]).trimmingCharacters(in: edges)
    }

    private static func single(_ text: String) -> Self? {
        var words = text
        for tail in endings
        where words.hasSuffix(tail) {
            words = String(words.dropLast(tail.count)).trimmingCharacters(in: edges)
            break
        }
        // Permit one time marker and one courtesy phrase in either order.
        let nowFirst = words.hasPrefix("现在")
        if nowFirst { words = String(words.dropFirst(2)).trimmingCharacters(in: edges) }
        for polite in ["麻烦你", "请帮我", "请你", "请"] where words.hasPrefix(polite) {
            words = String(words.dropFirst(polite.count)).trimmingCharacters(in: edges)
            break
        }
        if !nowFirst && words.hasPrefix("现在") {
            words = String(words.dropFirst(2)).trimmingCharacters(in: edges)
        }
        if ["再回到", "再返回", "再切回", "再接着做", "先切回", "先回到", "先返回", "先回去", "先回第", "先回最"].contains(where: words.hasPrefix) {
            words.removeFirst()
        }
        if ["恢复上一个任务", "切回上一个任务", "继续上一个任务", "回到上一个任务", "回到刚才的任务", "接着做上一个任务", "返回上个任务", "继续之前的任务", "恢复之前的任务"].contains(
            words)
        {
            return .previous
        }
        guard let lead = ["回到", "切回", "返回", "接着做", "继续做", "恢复", "继续", "回去", "回"].first(where: { words.hasPrefix($0) })
        else {
            return nil
        }
        let phrase = String(words.dropFirst(lead.count))
        if ["回", "回去"].contains(lead), !phrase.hasSuffix("任务") { return nil }
        if ["回到", "返回", "切回", "继续做", "恢复"].contains(lead),
            let captures = phrase.captures(#"(?:名为|叫)([\p{L}\p{N}]{2,12})的任务"#)
        {
            return key(for: captures[1])
        }
        if phrase.captures(#"(?:最初|最早|一开始|最开始|开始|原来|刚开始)(?:的|的?任务|的?那个任务|的?那个|的?那件事)"#) != nil { return .first }
        if ["上一个任务", "上个任务", "上一件事", "刚才那件事", "之前那件事", "刚才的任务", "之前的任务"].contains(phrase) { return .previous }
        let numerals = ["一", "二", "三", "四", "五", "六", "七", "八"]
        for n in ParkedTask.numbers {
            for value in [String(n), numerals[n - 1]] {
                if [
                    "第\(value)个任务", "第\(value)件事", "任务\(value)", "第\(value)项任务", "第\(value)件任务", "任务第\(value)项",
                    "第\(value)个", "任务\(value)号", "第\(value)个任务再接着做",
                ].contains(phrase) {
                    return .number(n)
                }
            }
        }
        return nil
    }
}

/// Capture only opaque IDs at the beginning of a sentence. Never carry an
/// action, permission, title or window handle into a provisional transcript.
public struct TaskChoices: Sendable, Equatable {
    private let ids: [TaskReference: UUID]
    private let tickets: [UUID: UUID]
    // Only unfinished work parked as conversational context can be selected by
    // a pronoun. Never resolve a saved editor, window or raw input this way.
    private let liveTopics: Set<UUID>
    func isTopic(_ slot:Int) -> Bool {
        guard let id = ids[.number(slot)] else { return false }
        return liveTopics.contains(id)
    }

    @MainActor init(_ runs: [ShelvedRun], now: TimeInterval) {
        let active = runs.filter { !$0.expired(at: now) && (!$0.model || $0.service != nil) }
        liveTopics = Set(active.filter { $0.contextual && !$0.row.readOnly && $0.uncertain == nil
            && $0.typing == nil && $0.spokenForm == nil && $0.draftCompletion == nil }.map(\.row.id))
        var byName = [TaskReference: UUID]()
        for item in active {
            byName[.number(item.row.number)] = item.row.id
            if let label = item.row.nickname, let index = TaskReference.key(for: label) {
                byName[index] = item.row.id
            }
        }
        byName[.previous] = active.last?.row.id
        byName[.first] = active.min { $0.trip.started < $1.trip.started }?.row.id
        ids = byName
        tickets = Dictionary(active.map { ($0.row.id, $0.ticket) }, uniquingKeysWith: { _, current in current })
    }

    public subscript(_ reference: TaskReference) -> UUID? { ids[reference] }
    /// Labels follow the very same mapping as spoken return requests. Slot
    /// numbers alone do not say which task started first or was last parked.
    public func position(of entry: ParkedTask) -> String? {
        guard tickets.count > 1, tickets[entry.id] == entry.revision else { return nil }
        switch (ids[.first] == entry.id, ids[.previous] == entry.id) {
        case (true, true): return "最初 · 上一个"
        case (true, false): return "最初"
        case (false, true): return "上一个"
        case (false, false): return nil
        }
    }
    public func changed(_ text: String, since previous: Self) -> Bool {
        guard let request = TaskReference.parse(text) else { return false }
        return changed(request, since: previous)
    }
    func changed(_ request: TaskReference, since previous: Self) -> Bool {
        guard let id = ids[request] else { return previous.ids[request] != nil }
        return previous.ids[request] != id || tickets[id] != previous.tickets[id]
    }
}

/// A display row. No pixels, event stream, credentials or transcript are stored here.
public struct ParkedTask: Equatable, Sendable, Identifiable {
    static let numbers = 1...8
    // A restored draft may be parked once more at the same step. Invalidate
    // both the previous menu row and any utterance that began with that row.
    var revision = UUID()
    public enum State: String, Sendable { case draft, question, checkResult, uncertain, unfinishedText }
    public let state: State
    public var readOnly: Bool { state == .checkResult || state == .uncertain }
    /// Number of graphemes reported by the input driver, not a claim
    /// about what appeared on screen. No literal is kept in this counter.
    struct Writing: Equatable, Sendable {
        let sent: Int
        let total: Int
        init?(continuation: TypingContinuation?, completion: DraftCompletion?) {
            if let continuation {
                sent = continuation.prefix.count
                total = sent + continuation.suffix.count
            } else if let completion {
                sent = completion.value.count
                total = sent
            } else {
                return nil
            }
        }
    }
    var writing: Writing? = nil
    public var progress: String {
        if let writing, !readOnly {
            if state == .unfinishedText { return "已发 \(writing.sent)/\(writing.total) 字，核对后补写" }
            if state == .draft { return "已发 \(writing.total) 字，待核对按钮" }
        }
        switch state {
        case .draft: return steps == 0 ? "尚未执行" : "已记录 \(steps) 步"
        case .question: return "等待你回答"
        case .unfinishedText: return "输入中断，核对后仅补写余下文字"
        case .checkResult: return "已发出最后一步，待核对结果"
        case .uncertain: return "中断时可能已生效，请核对"
        }
    }
    public let id: UUID
    public let number: Int
    public let title: String
    public let app: String
    public let steps: Int
    public let since: Date
    public var command: String { "返回第\(number)个任务" }
    public internal(set) var nickname: String? = nil
    public var suggestedCommand: String {
        if let nickname { return "返回名为" + nickname + "的任务" }
        return command
    }
}

/// Platforms can raise one previously observed window. They must verify its identity
/// again after activation. Absence of this feature only permits the current window.
public typealias WindowBookmark = @MainActor (Focus) async throws -> Void

@MainActor public protocol WindowReturning: WorkSurface {
    func returnToWindow(_ focus: Focus) async throws
    /// Bind a window while it is focused. A failed bookmark must never fall
    /// back to a lookalike. Its lifetime is bounded by the in-memory task.
    func bookmark(for focus: Focus) -> WindowBookmark?
}

extension WindowReturning {
    public func bookmark(for focus: Focus) -> WindowBookmark? { nil }
}

/// Local, task-scoped evidence, used solely to reject replay. No screenshot,
/// action queue, existing selection or permission to submit is transferable.
struct ResumeReceipts {
    var entries = LiveEntryReceipts()
    var inputs = AutomaticInputReceipts()
    var run = InputRun()
    init() {}
    init(entries:LiveEntryReceipts, inputs:AutomaticInputReceipts, run:InputRun) {
        self.entries = entries.parked()
        self.inputs = inputs.withoutImages()
        self.run = run
    }
}

@MainActor struct ShelvedRun {
    /// Two handoffs can concern the same task ID but different steps.
    var ticket: UUID { row.revision }
    var row: ParkedTask
    var trip: Trip
    let window: Focus
    let screen: UInt32
    var local: [Instruction]
    var model: Bool
    weak var service: ScreenPlanner?
    let uncertain: SailAction?
    let typing: TypingContinuation?
    let draftCompletion: DraftCompletion?
    let spokenForm: SpokenForm?
    let previousFields: DraftFields
    let entered: String?
    let wasGuide: Bool
    let stepLimit: Int
    let requestLimit: Int
    let received: Set<String>
    let receipts: Set<SubmissionReceipt>
    var remainingLabel: String?
    var question: String?
    // A repeat preview updates recency, but only delivered progress starts a
    // fresh retention interval. Keep these clocks independent.
    static let lifetime: TimeInterval = 3600
    let timestamp: TimeInterval
    let parkedAt: TimeInterval
    var contextual = false
    var deadline: TimeInterval { timestamp + (contextual ? ConversationHistory.lifetime : Self.lifetime) }
    func expired(at now: TimeInterval) -> Bool { now >= deadline }
    var bookmark: WindowBookmark? = nil
    // Selected-display thumbnail, scoped to its private call. Never a basis
    // for locating a target or verifying the recovered window.
    var returnView: Data? = nil
    var evidence = ResumeReceipts()

    /// Stable ordering among tasks with equal recovery cost. Prefer losing
    /// an unstarted, unnamed draft to a named task or an open question.
    static func evictionIndex(in runs: [Self], service: ScreenPlanner?, protecting ids: Set<UUID>) -> Int? {
        var victim: Int?
        func cost(_ record:Self) -> Int {
            (record.row.nickname == nil ? 0 : 8) + (record.row.state == .question ? 4 : 0)
                + (record.row.steps > 0 ? 2 : 0) + (record.trip.notes.isEmpty ? 0 : 1)
        }
        for i in runs.indices {
            let run = runs[i]
            guard run.contextual, !ids.contains(run.row.id), run.matches(service),
                  !run.row.readOnly, run.typing == nil, run.draftCompletion == nil, run.uncertain == nil else { continue }
            if let existing = victim, cost(runs[existing]) <= cost(run) { continue }
            victim = i
        }
        return victim
    }
    func matches(_ service: ScreenPlanner?) -> Bool {
        !model || self.service != nil && self.service === service
    }
    func check(_ scene: Snapshot, text: Bool) throws {
        guard screen == scene.monitor.id, window.sameWindow(as: scene.focus), !scene.focus.secure,
            !Boundary.restricted(scene.focus.bundle)
        else {
            throw SailError("原任务的窗口已关闭、切换或受保护。未继续操作，请先找回原窗口。")
        }
        if text, let entered {
            guard let field = window.field, scene.focus.field == field, scene.focus.textFocus != false,
                scene.confirmsEnteredText(entered)
            else {
                throw SailError("原草稿或输入焦点无法核对，已保留任务。请检查草稿后再决定下一步。")
            }
            guard previousFields.matchesOthers(on: scene, origin: window) else {
                throw SailError("之前填写的其他栏位发生变化或无法核对。请检查整个表单，未继续提交。")
            }
        }
    }
    static func replayable(_ instruction: Instruction) -> Bool {
        switch instruction {
        case .locate, .read: true
        case .holdPointer: false
        case .direct(let item):
            switch item.action {
            case .text, .key, .scroll(_, nil), .pause, .awaitChange, .answer: true
            default: false
            }
        }
    }
}

/// A bounded local continuation for "type X, then click Y" requests. The only
/// data retained about the last button is its user-specified visible name.
/// The user sees the newly located button and must authorize it after returning.
enum FinalLabel {
    static func extract(from instruction: Instruction, goal: String, scene: Snapshot) -> String? {
        let label: String
        switch instruction {
        case .locate(let name, .click(.single, let modifiers)) where modifiers.isEmpty:
            guard let hit = exact(name, in: scene) else { return nil }
            label = hit.text.trimmed
        case .direct(let item):
            guard !item.needsPermission, case .click(let point, .single) = item.action else { return nil }
            let nearby = scene.words.filter { $0.area.contains(point) }
            guard nearby.count == 1, let hit = nearby.first, !hit.requiresReview,
                exact(hit.text, in: scene) != nil
            else { return nil }
            label = hit.text.trimmed
        default: return nil
        }
        guard (2...48).contains(label.count), !label.contains(where: { $0.isNewline }) else { return nil }
        return requested(goal) == label ? label : nil
    }

    static func requested(_ goal: String) -> String? {
        // The final clause, not a substring or a quote elsewhere in the request,
        // must positively identify the button. Never infer a destination from a model memo.
        let edge = CharacterSet(charactersIn: "。.!！")
        let clause =
            goal.trimmingCharacters(in: edge).components(separatedBy: CharacterSet(charactersIn: "，,。；;\n")).last?
            .trimmed ?? ""
        var tail = clause
        for word in ["然后", "最后", "再", "接着", "之后", "then ", "finally "] where tail.hasPrefix(word) {
            tail = String(tail.dropFirst(word.count)).trimmed
            break
        }
        for word in ["点击", "点按", "单击", "选择", "按下", "click ", "select "] where tail.hasPrefix(word) {
            tail = String(tail.dropFirst(word.count)).trimmed
            break
        }
        let label = tail.unquoted
        guard (2...48).contains(label.count), !label.contains(where: { $0.isNewline }),
            !goal.normalized.hasAny([
                "不要", "不可以", "不想", "别点", "不用", "取消", "不要再", "不必", "先别", "暂时不", "勿", "不许", "不要按", "don't", "not",
                "never", "除非", "如果", "当且仅当", "是否", "？", "?",
            ])
        else { return nil }
        return label
    }
    static func exact(_ label: String, in scene: Snapshot) -> WordBox? {
        guard let hit = try? WordLocator.locate(label, in: scene.words, partial: false),
            hit.text.trimmed == label.trimmed, !hit.requiresReview,
            scene.words.filter({ $0.text.normalized == label.normalized }).count == 1
        else { return nil }
        return hit
    }
}

/// Once a form has actually received text, remember the name of any following
/// control and the kind of confirmation key that was sent. Do not retain pixels
/// or use an abandoned coordinate to locate a target in another window.
enum SubmissionReceipt: Hashable, Sendable {
    case button(String)
    case key(Chord)
    func isFinal(in goal: String) -> Bool {
        switch self {
        case .key(let key):
            let phrase = goal.normalized.trimmingCharacters(in: .punctuationCharacters)
            if key.key == "return" {
                return DraftRequest.explicitReturn(goal)
                    || ["回车", "回车确认", "回车确定", "enter", "return"].contains(where: phrase.hasSuffix)
            }
            return key.description == "command+s"
                && ["保存", "command+s", "cmd+s", "⌘s"].contains(where: phrase.hasSuffix)
        case .button(let name): return FinalLabel.requested(goal)?.normalized == name
        }
    }
    /// If a later frame only contains the coarse reading, retain both
    /// names of the *already sent* event. Revalidation of a batch ensured
    /// the same window and unchanged target immediately before dispatch.
    static func attempted(_ item: PlanItem, current: Snapshot, original: Snapshot?) -> Set<Self> {
        var result = Set<Self>()
        if let actual = Self(item, in: current) { result.insert(actual) }
        if let original, original.monitor == current.monitor, original.focus.sameWindow(as: current.focus),
            let selected = item.target, item.needsPermission, case .click(_, .single) = item.action,
            let earlier = Self(item, in: original), earlier == .button(selected.normalized)
        {
            result.insert(earlier)
        }
        return result
    }

    init?(_ item: PlanItem, in scene: Snapshot) {
        switch item.action {
        case .key(let key) where key.key == "return" || key.description == "command+s": self = .key(key)
        case .click(let p, _):
            let hits = scene.words.filter { $0.area.contains(p) }
            // Two readings at one identical rectangle are kept after fine
            // recognition. Remember the reviewed target only to forbid replay.
            // This must never make the same button eligible for auto-click.
            let label: String?
            if hits.count == 1 {
                label = hits.first?.text
            } else if hits.count == 2, item.needsPermission, let selected = item.target,
                hits.allSatisfy({ $0.requiresReview && $0.area == hits[0].area }),
                hits[0].text != hits[1].text, p == hits[0].area.center,
                hits.filter({ $0.text == selected }).count == 1
            {
                label = selected
            } else {
                return nil
            }
            guard let name = label?.normalized.nilIfEmpty, name.count <= 140,
                !name.allSatisfy(\.isNumber)
            else { return nil }
            self = .button(name)
        default: return nil
        }
    }
}
