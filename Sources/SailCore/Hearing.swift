import Foundation

public enum ListenStyle: String, Sendable {
    case hold, sentence, continuous, dictation
}

public struct ListeningPolicy: Sendable {
    public var language: String
    public var wake: String
    public var silence: Double
    public var appleNetwork: Bool
    public var hints: [String]
    public var decoder: LocalVoiceMode = .system
    /// Extra words for the on-device recognizers when tasks can be resumed.
    /// Never include the goal, names, drafts, window titles or other screen content.
    public mutating func addReturnPhrases() {
        guard language.lowercased().hasPrefix("zh"), !appleNetwork else { return }
        let positions = Array("一二三四五六七八").map { "返回第" + String($0) + "个任务" }
        let general = ["回到最初的任务", "上一个任务", "切回", "从中断处继续", "接着做", "紧急停止", "立即停止", "停止操作"]
        for value in positions + general where !hints.contains(value) { hints.append(value) }
    }
    public var contextualWords: [String] {
        [wake, "声帆", "访达", "备忘录", "撤销", "圈出", "向下滚动", "暂停", "停止", "确认执行"] + hints
    }
    public init(
        language: String = "zh-CN", wake: String = "声帆", silence: Double = 1.1,
        appleNetwork: Bool = false, hints: [String] = []
    ) {
        self.language = language
        self.wake = String(wake.trimmed.prefix(16)).nilIfEmpty ?? "桌面助手"
        self.silence = min(2.8, max(0.6, silence))
        self.appleNetwork = appleNetwork
        self.hints = Array(hints.compactMap { String($0.trimmed.prefix(40)).nilIfEmpty }.prefix(50))
    }

    /// Return only text suitable for public captions. Unaddressed speech in a
    /// continuous session must not be echoed onto a shared display.
    public func visibleDraft(_ input: String, style: ListenStyle) -> String {
        let text = input.trimmed
        guard style == .continuous else { return text }
        if ConversationCue.recognize(text) == .stop { return text }
        return Utterance(text, final: false).addressed(to: wake) ?? ""
    }

    /// A provisional interruption can only put work on hold. A final utterance
    /// is required even for "resume", and approvals go through the normal time check.
    public func interrupts(_ input: String, style: ListenStyle) -> Bool {
        guard style == .continuous else { return false }
        let proposed = visibleDraft(input, style: style)
        if proposed.isEmpty {
            // A standalone full wake phrase sometimes arrives a whole
            // recognition block before the first verb. Only a temporary
            // pause is allowed. A short custom name must wait for the verb.
            let name = wake.trimmed
            guard name.count >= 3, input.utf8.count <= 192 else { return false }
            var draft = input.trimmed
            while let end = draft.last, "，,。.:：！!".contains(end) { draft.removeLast() }
            return [name, "你好" + name, "嘿" + name, "嗨" + name, "Hey " + name].contains {
                draft.trimmed.compare($0, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            }
        }
        switch ConversationCue.recognize(proposed) {
        case .approve, .next, .resume: return false
        default: return true
        }
    }

    /// A continuous session never treats a bystander's words as a command. A bare emergency
    /// stop is intentionally accepted. Approvals still require both the prefix and a fresh start.
    public func route(_ phrase: Utterance, style: ListenStyle) -> Utterance? {
        guard phrase.final, !phrase.words.trimmed.isEmpty else { return nil }
        var result = phrase
        if style == .continuous {
            if let direct = phrase.addressed(to: wake) {
                result.words = direct
            } else if ConversationCue.recognize(phrase.words) != .stop {
                return nil
            }
        } else if style != .dictation, let stripped = phrase.addressed(to: wake) {
            result.words = stripped
        }
        return result
    }
}

/// All times are measured relative to start, on a monotonic clock. The speech timestamps
/// are independent of the point when Apple's recognizer delivers the final transcript.
public struct PhraseWindow: Sendable {
    public enum End: Equatable, Sendable { case trailingSilence, timeout, silent, unheard }
    private(set) public var onset: Double?
    private(set) public var pulse: Double?
    private(set) public var heardText = false
    private var loudFrames = 0
    private var background = 0.002
    public init() {}

    @discardableResult public mutating func level(_ rms: Double, at time: Double) -> Double {
        let amplitude = max(0, min(1, rms.isFinite ? rms : 0))
        if amplitude > max(0.009, 3.5 * background) {
            onset = onset ?? max(0, time - 0.14)
            loudFrames += 1
            pulse = time
        } else {
            background = 0.95 * background + 0.05 * amplitude
        }
        let db = 20 * log10(max(0.00001, amplitude))
        return min(1, max(0, (db + 56) / 48))
    }
    public mutating func caption(at time: Double) {
        heardText = true
        // With an unmeasurably soft voice assume the phrase began at the start of
        // capture. Underestimating its age could incorrectly approve a later prompt.
        onset = onset ?? 0
        pulse = time
    }
    public var audible: Bool { heardText || loudFrames >= 3 }
    public func end(at time: Double, mode: ListenStyle, silence: Double) -> End? {
        if time >= 48 { return heardText ? .timeout : (audible ? .unheard : .silent) }
        if mode == .hold || mode == .dictation { return nil }
        if let pulse, time - pulse >= silence {
            if heardText { return .trailingSilence }
            if audible && time - pulse >= max(silence, 2.4) { return .unheard }
        }
        if mode == .sentence, time >= 7.5, !heardText { return audible ? .unheard : .silent }
        return nil
    }
}

/// An unresolved transcript is a suggestion for editing. The generation
/// belongs to one completed utterance, never to a row number in the UI.
package struct SpeechReview: Identifiable, Sendable {
    package let id = UUID()
    package let options: [String]
    package let origin: TaskChoices

    package init(_ readings: [String], at origin: TaskChoices) {
        self.origin = origin
        var lines = [String]()
        for value in readings.prefix(2) where !value.trimmed.isEmpty {
            if !lines.contains(value) { lines.append(value) }
        }
        options = lines
    }

    package func text(_ position: Int, from generation: UUID, current: TaskChoices) -> String? {
        guard generation == id, options.indices.contains(position) else { return nil }
        let phrase = options[position]
        guard !current.changed(phrase, since: origin) else { return nil }
        return phrase
    }
}
