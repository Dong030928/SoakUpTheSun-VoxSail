import AppKit
import MacBridge
import SailCore
import SwiftUI

struct MicrophoneSettings: View {
    @ObservedObject var studio: Studio
    @ObservedObject var check: MicrophoneCheck
    @ObservedObject var access: PermissionBook
    @LocalState private var inputs: [Microphone] = []
    private var selected: String? { studio.preferences.microphoneID }
    private var missing: Bool { selected != nil && !inputs.contains { $0.id == selected } }
    private var busy: Bool { studio.working || studio.voice.live }
    private var current: String {
        if missing { return "原设备已断开，请刷新或重新选择。" }
        if selected == nil, let standard = inputs.first(where: \.isDefault) {
            return "当前使用 " + standard.name
        }
        return "只影响声帆，不更改系统输入。"
    }

    var body: some View {
        SettingsGroup("麦克风") {
            OptionLine("输入设备", current) {
                HStack(spacing: 9) {
                    Picker("输入设备", selection: $studio.preferences.microphoneID) {
                        Text("跟随系统默认").tag(String?.none)
                        if missing { Text("设备不可用").tag(selected) }
                        ForEach(inputs) { device in
                            Text(device.title(in: inputs)).tag(Optional(device.id))
                        }
                    }.labelsHidden().frame(width: 218)
                    Button {
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 14)
                    }.buttonStyle(PressStyle(.outline, compact: true)).help("刷新设备列表").accessibilityLabel("刷新麦克风")
                }.disabled(check.active || busy)
            }
            Divider()
            OptionLine("本机试音", "只显示音量。不会识别、保存或上传声音。") {
                HStack(spacing: 12) {
                    HStack(spacing: 3) {
                        ForEach(0..<20, id: \.self) { index in
                            let filled = check.active && check.level * 20 > Double(index)
                            let ink: Color = index > 17 ? .sunset : .lagoon
                            Capsule().fill(filled ? ink : Color.subtle.opacity(0.16))
                                .frame(width: 4, height: index.isMultiple(of: 5) ? 18 : 14)
                        }
                    }.animation(.linear(duration: 0.06), value: check.level)
                        .accessibilityElement(children: .ignore).accessibilityLabel("当前输入音量")
                        .accessibilityValue(check.active ? "\(Int(100 * check.level))%" : "未试音")
                    if check.active {
                        Button("停止 · \(check.seconds) 秒") { check.cancel() }
                            .buttonStyle(PressStyle(.stop, compact: true))
                    } else if access.allowed.contains(.mic) {
                        Button("试音 5 秒") { check.start(selected) }
                            .buttonStyle(PressStyle(.tinted, compact: true)).disabled(busy || missing || studio.preview)
                    } else {
                        Button("麦克风权限") { studio.open(.access) }
                            .buttonStyle(PressStyle(.outline, compact: true))
                    }
                }
            }
            if !check.report.isEmpty { NoteLine(check.report) }
        }.onAppear { reload() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !check.active { reload() }
            }
            .onDisappear { check.cancel() }
        VoiceExitSettings(aliases:$studio.preferences.voiceAliases, wake:studio.preferences.listening.wake)
            .disabled(busy || check.active || studio.preview)
    }

    private func reload() {
        guard !studio.preview else { return }
        inputs = Microphone.available()
        if !check.active && !check.report.isEmpty { check.cancel() }
    }
}

private struct VoiceExitSettings: View {
    @Binding var aliases: VoiceCommandAliases
    let wake: String
    @LocalState private var phrase = ""
    @LocalState private var action = VoiceCommandAliases.Action.finish
    @LocalState private var warning = ""

    private func add() {
        guard !phrase.trimmed.isEmpty else { return }
        do {
            var updated = aliases
            try updated.add(phrase,action:action,wake:wake)
            aliases = updated
            phrase = ""
            warning = ""
        } catch {
            warning = error.localizedDescription
        }
    }

    var body: some View {
        SettingsGroup("自定义结束口令") {
            OptionLine("说出整句时", action == .stop
                       ? "停止任务和聆听，清除标注。"
                       : "结束当前任务，保留标注。连续聆听会继续。") {
                Picker("口令作用",selection:$action) {
                    Text("结束任务").tag(VoiceCommandAliases.Action.finish)
                    Text("全部停止").tag(VoiceCommandAliases.Action.stop)
                }.pickerStyle(.segmented).labelsHidden().frame(width:186)
            }
            HStack(spacing:10) {
                TextField("例如「到此为止」，只填短语",text:$phrase)
                    .inputShell(padding:8)
                    .accessibilityLabel("新口令")
                    .onSubmit { add() }
                    .onChange(of:phrase) { _, _ in warning = "" }
                Button("添加") { add() }
                    .buttonStyle(PressStyle(.tinted,compact:true)).disabled(phrase.trimmed.isEmpty)
            }
            if !warning.isEmpty { NoteLine(warning,warning:true) }
            ForEach(aliases.entries) { item in
                Divider()
                HStack(spacing:12) {
                    Text(item.phrase).rowTitle()
                    Spacer()
                    if item.conflicts(with:wake) {
                        Text("与唤醒词冲突，已停用").foregroundStyle(Color.sunset)
                    }
                    Text(item.action == .stop ? "全部停止" : "结束任务").guideText(12.5)
                    Button("移除") { aliases.remove(item) }
                        .buttonStyle(PressStyle(.quiet,compact:true))
                        .accessibilityLabel("移除口令「\(item.phrase)」")
                }
            }
            NoteLine("口令只保存在本机。适用于按住说话、单句和连续聆听，连续聆听需先说「\(wake)」。实时对话和听写输入不使用这些口令。")
        }
    }
}
