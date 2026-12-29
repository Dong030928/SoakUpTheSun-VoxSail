import AVFoundation
import AppKit
import ApplicationServices
import MacBridge
import SailCore
import Speech

typealias Capability = LocalPermission

extension LocalPermission {
    var why: String {
        switch self {
        case .mic: return "试音、录入语音指令和实时对话时采集声音。只用键盘可以不开启。"
        case .speech: return "将声音转成指令。默认要求 Apple 本机识别。"
        case .capture: return "观察目标、识别文字、核对画面。仅采集图像，不采集系统声音。"
        case .accessibility: return "检查当前输入焦点，并代你点按、滚动和输入文字。"
        case .listen: return "检测你接手键鼠和连按两次 Esc。只读取事件类别、位置和快捷键。"
        }
    }
    var symbol: String {
        switch self {
        case .mic: return "mic.fill"
        case .speech: return "waveform"
        case .capture: return "display"
        case .accessibility: return "figure.arms.open"
        case .listen: return "keyboard"
        }
    }
    var anchor: String {
        switch self {
        case .mic: return "Microphone"
        case .speech: return "SpeechRecognition"
        case .capture: return "ScreenCapture"
        case .accessibility: return "Accessibility"
        case .listen: return "ListenEvent"
        }
    }
    @MainActor func check() -> Bool {
        switch self {
        case .mic: return VoiceInput.micStatus == .authorized
        case .speech: return VoiceInput.speechStatus == .authorized
        case .capture: return SystemView.canReadScreen()
        case .accessibility: return SystemView.canControl()
        case .listen: return SystemView.canListen()
        }
    }
    @MainActor func request() async {
        switch self {
        case .mic: _ = await VoiceInput.allowMic()
        case .speech: _ = await VoiceInput.allowSpeech()
        case .capture: _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            let settings = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(settings as CFDictionary)
        case .listen: _ = CGRequestListenEventAccess()
        }
    }
    @MainActor func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + anchor),
            NSWorkspace.shared.open(url)
        {
            return
        }
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(settings)
        }
    }
}

@MainActor final class PermissionBook: ObservableObject {
    @Published private(set) var allowed = Set<Capability>()
    @Published private(set) var requested = Set<Capability>()
    @Published private(set) var requesting: Capability?
    private let preview: Bool
    init(preview: Bool) {
        self.preview = preview
        if preview { allowed = [.mic, .speech] } else { refresh() }
    }
    func refresh() {
        guard !preview else { return }
        allowed = Set(Capability.allCases.filter({ $0.check() }))
        if VoiceInput.micStatus == .denied { requested.insert(.mic) }
        if VoiceInput.speechStatus == .denied { requested.insert(.speech) }
    }
    var appName: String { Bundle.main.bundleURL.lastPathComponent }
    func locateApp() {
        guard !preview else { return }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
    func ask(_ right: Capability) {
        guard !preview, requesting == nil else { return }
        if requested.contains(right) || allowed.contains(right) {
            right.openPrivacy()
            return
        }
        requesting = right
        Task {
            await right.request()
            requested.insert(right)
            requesting = nil
            refresh()
        }
    }
}
