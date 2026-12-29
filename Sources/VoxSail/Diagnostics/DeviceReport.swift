import AVFoundation
import AppKit
import MacBridge
import SailCore
import Speech

/// The command prints only counts and capability flags, never a screen title, hardware ID or service credential.
@MainActor enum DeviceReport {
    static func run() {
        print("本机处理核心  " + EngineInfo.name + (EngineInfo.ready ? " · 就绪" : " · 未就绪"))
        print("本机中英文识字  Apple Vision · 版本 \(TextVision.documentRevision)")
        let locale = Locale(identifier: "zh-CN")
        let recognizer = SFSpeechRecognizer(locale: locale)
        print("声帆设备检查 · \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("显示器 \(SystemView.monitors().count) 块，音频输入 \(Microphone.available().count) 个")
        print("普通话本机识别能力 \(recognizer?.supportsOnDeviceRecognition == true ? "有" : "未报告")")
        for capability in Capability.allCases {
            let allowed = capability.check()
            var result = allowed ? "已允许" : "未允许"
            if capability == .mic && VoiceInput.micStatus == .notDetermined { result = "尚未请求" }
            if capability == .speech && VoiceInput.speechStatus == .notDetermined { result = "尚未请求" }
            print("\(capability.title)    \(result)")
        }
        print("系统事件发送    \(CGPreflightPostEventAccess() ? "已允许" : "未允许")")
        print("仅检查当前程序。没有发起权限申请、截图、开麦或登录。")
    }

    static func meter() async throws {
        guard VoiceInput.micStatus == .authorized else { throw SailError("请先在声帆的「系统权限」中允许麦克风。") }
        let session = MicrophoneCheck()
        defer { session.cancel() }
        session.start(Preferences.load().microphoneID)
        while session.active {
            try await Task.sleep(for: .milliseconds(100))
        }
        print(session.report)
    }
}
