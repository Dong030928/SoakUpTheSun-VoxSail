import AppKit
import MacBridge
import SailCore

@MainActor final class DeviceLab: ObservableObject {
    typealias Kind = TrialReceipt.Kind
    @Published private(set) var running: Kind?
    @Published private(set) var hint = ""
    @Published private(set) var error = false
    @Published private(set) var readings: [Kind: TrialReceipt] = [:]
    @Published private(set) var selectedRoute: WindowTrial.Route = .first

    func choose(_ route: WindowTrial.Route) {
        guard running == nil, selectedRoute != route else { return }
        selectedRoute = route
        error = false
        hint = ""
    }

    func lastResult(_ kind: Kind) -> TrialReceipt? {
        guard let receipt = readings[kind] else { return nil }
        return receipt.matches(kind, route: selectedRoute) ? receipt : nil
    }
    @Published private(set) var level: Double = 0
    var onState: (() -> Void)?
    private let listener = VoiceInput()
    private var work: Task<Void, Never>?
    private var session = UUID()
    private var began = Date()
    private var peak = 0.0
    private let preview: Bool
    private let directory = URL.applicationSupportDirectory.appending(
        path: "VoxSail/DeviceChecks", directoryHint: .isDirectory)
    private func receiptFile(_ kind: Kind) -> URL { directory.appending(path: kind.rawValue + ".json") }
    init(preview: Bool) {
        self.preview = preview
        if preview { return }
        for kind in Kind.allCases {
            guard let data = try? Data(contentsOf: receiptFile(kind)), data.count < 4096,
                let receipt = try? JSONDecoder().decode(TrialReceipt.self, from: data), receipt.kind == kind
            else { continue }
            readings[kind] = receipt
            if kind == .relay { selectedRoute = receipt.relayRoute ?? .first }
        }
    }
    func cancel(_ reason: String = "已停止本机实测。") {
        guard running != nil else { return }
        end()
        hint = reason
        error = false
        onState?()
    }
    private func end() {
        session = UUID()
        work?.cancel()
        work = nil
        listener.onChange = nil
        listener.deliver = nil
        listener.cancel()
        running = nil
        level = 0
    }
    private func complete(_ receipt: TrialReceipt, explanation: String) {
        guard running == receipt.kind else { return }
        end()
        hint = explanation
        error = !receipt.passed
        readings[receipt.kind] = receipt
        do {
            let manager = FileManager.default
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = receiptFile(receipt.kind)
            let data = try JSONEncoder().encode(receipt)
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { hint += " 结果只保留在本次窗口。" }
        onState?()
    }
    func clear() {
        guard !preview, running == nil else { return }
        for kind in Kind.allCases { try? FileManager.default.removeItem(at: receiptFile(kind)) }
        readings.removeAll()
        hint = ""
    }
    func start(_ kind: Kind, microphone: String?, decoder: LocalVoiceMode) {
        guard !preview, running == nil else { return }
        error = false
        began = Date()
        running = kind
        let ticket = UUID()
        session = ticket
        onState?()
        if kind == .relay || kind == .split {
            let route = selectedRoute
            hint = "即将打开三个独立练习窗。点任一练习窗口即可停止。"
            work = Task { [weak self] in
                _ = await TextVision.warmUp().value
                guard let self, session == ticket else { return }
                do {
                    let update: (String) -> Void = { [weak self] text in
                        if self?.session == ticket { self?.hint = text }
                    }
                    let outcome: TrialReceipt
                    let detail: String
                    if kind == .split {
                        outcome = try await WindowTrial.splitRelay(progress: update)
                        detail = "A → B → A → C → A。在第 5 和第 10 个字处中断。A 的 15 个字逐一核对无误，三页各保存一次。"
                    } else {
                        outcome = try await WindowTrial.relay(route: route, progress: update)
                        detail = (outcome.interruptionSummary ?? route.result) + " 共确认 \(outcome.guardChecks) 步，点击 \(outcome.clicks) 次，全局输入 0 次。"
                    }
                    guard session == ticket else { return }
                    complete(outcome, explanation: detail)
                } catch is CancellationError {
                    guard session == ticket else { return }
                    cancel("接力已停止。三个临时窗口已关闭。")
                } catch {
                    guard session == ticket else { return }
                    var failure = TrialReceipt(kind, start: began, ok: false)
                    if kind == .relay { failure.relayRoute = route }
                    complete(failure, explanation: error.localizedDescription)
                }
            }
        } else if kind == .window {
            hint = "正在预热本机识别。出现临时窗口后，请松开键鼠。"
            work = Task { [weak self] in
                _ = await TextVision.warmUp().value
                guard let self, session == ticket else { return }
                do {
                    let r = try await InterappTrial.start { [weak self] text in
                        if self?.session == ticket { self?.hint = text }
                    }
                    guard session == ticket else { return }
                    var receipt = TrialReceipt(.window, start: began, ok: true)
                    receipt.frames = r.frames
                    receipt.reads = r.inferences
                    receipt.clicks = r.clicks
                    receipt.characters = r.letters
                    receipt.guardChecks = r.checks
                    complete(receipt, explanation: "两个按钮各触发一次，\(r.letters) 个中英文字符完全一致。临时窗口已关闭。")
                } catch {
                    guard session == ticket else { return }
                    complete(TrialReceipt(.window, start: began, ok: false), explanation: error.localizedDescription)
                }
            }
        } else {
            peak = 0
            hint = "正在检查本机普通话识别…"
            listener.deliver = { [weak self] words, _ in
                guard let self, session == ticket else { return }
                let ok = TrialReceipt.recognizesExample(words)
                var receipt = TrialReceipt(.speech, start: began, ok: ok)
                receipt.hadSignal = peak > 0 || !words.words.isEmpty
                complete(receipt, explanation: ok ? "语音识别和指令解析都通过。没有实际滚动屏幕。" : "听到了语音，内容和示例不一致。请重新读「向下滚动五行」。")
            }
            listener.onChange = { [weak self] in
                guard let self, session == ticket else { return }
                switch listener.phase {
                case .failed:
                    var receipt = TrialReceipt(.speech, start: began, ok: false)
                    receipt.hadSignal = peak > 0.06
                    complete(receipt, explanation: listener.message)
                case .hearing: hint = "现在请说「向下滚动五行」，说完稍停。"
                case .converting: hint = "正在本机核对指令，不会执行。"
                default: break
                }
            }
            var test = ListeningPolicy(language: "zh-CN", silence: 1.0, appleNetwork: false)
            test.decoder = decoder
            listener.start(.sentence, policy: test, microphoneID: microphone)
            work = Task { [weak self] in
                for _ in 0..<200 {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    guard let self, session == ticket else { return }
                    level = listener.level
                    peak = max(level, peak)
                }
                self?.cancel("本次试音已超时。检查权限与输入设备后可重试。")
            }
        }
    }
}

extension WindowTrial.Route {
    var choice: String {
        switch self {
        case .first: return "先回 A"
        case .reverse: return "最后回 A"
        case .renamed: return "按新名称找回"
        case .changed: return "A 已被修改"
        case .closed: return "A 已关闭"
        case .twoDrafts: return "补写先回 A"
        case .twoDraftsReverse: return "补写先回 B"
        }
    }
    var explanation: String {
        switch self {
        case .first: return "A、B 写好暂不保存。完成 C 后先回 A，再回 B。A 的保存按钮会换位置。"
        case .reverse: return "A、B 暂停后先完成 C。回 B 保存，再回最初的 A，三页都只保存一次。"
        case .renamed: return "给 A 改名为「周末行程」。完成 C 后按新名称找回 A，最后继续 B。"
        case .changed: return "完成 C 后模拟有人修改 A。返回时要保留新内容，跳过 A 的保存，继续 B。"
        case .closed: return "完成 C 后关闭 A。返回时不能改写其他窗口，要能单独完成 B。"
        case .twoDrafts: return "A、B 各写到一半就切走。完成 C 后先接回 A，再补齐 B。逐字检查两份草稿。"
        case .twoDraftsReverse: return "A、B 同时留下两份未写完的草稿。完成 C 后先补 B，最后回 A。保存按钮会换位置。"
        }
    }
    var result: String {
        switch self {
        case .first: return "A → B → C → A → B。A 的按钮换位后仍命中，三页各保存一次。"
        case .reverse: return "A → B → C → B → A。最后回到原来的 A，三页各保存一次。"
        case .renamed: return "A → B → C → A → B。按新名称找回了 A，三页各保存一次。"
        case .changed: return "A 的人工改稿保留，未提交。B、C 分别保存一次。"
        case .closed: return "A 已关闭，未向其他页面补交。B、C 分别保存一次。"
        case .twoDrafts: return "A → B → C → A → B。按顺序补写两份未完成的草稿，三页共 33 个字，各保存一次。"
        case .twoDraftsReverse: return "A → B → C → B → A。先补 B，最后接回最初的 A。三页共 33 个字，各保存一次。"
        }
    }
}
