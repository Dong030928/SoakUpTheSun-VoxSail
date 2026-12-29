import MacBridge
import SailCore
import SwiftUI

struct LabCard: View {
    @ObservedObject var studio: Studio
    @ObservedObject var lab: DeviceLab
    @ObservedObject var book: PermissionBook
    var body: some View {
        SettingsGroup("本机实测") {
            row(.relay, "三窗接力", lab.selectedRoute.explanation, [])
            Divider()
            row(.split, "半句接力", "写到第 5、第 10 个字时各换一次任务。自动确认补写和保存，无需授权。", [])
            Divider()
            row(.window, "临时窗口", "独立窗口内点按、输入并核对 14 个字符。测试时请松开键鼠。", [.capture, .accessibility, .listen])
            Divider()
            row(.speech, "本机语音", "开始后请说「向下滚动五行」。只核对识别结果，不执行指令。", [.mic, .speech])
            if lab.running == .speech {
                ProgressView(value: lab.level).tint(Color.lagoon).accessibilityLabel("实时音量")
            }
            if !lab.hint.isEmpty {
                Label(
                    lab.hint,
                    systemImage: lab.running != nil ? "hourglass" : lab.error ? "exclamationmark.circle" : "info.circle"
                )
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(lab.error ? Color.sunset : Color.tide)
                .fixedSize(horizontal: false, vertical: true)
            } else if !studio.notice.isEmpty {
                NoteLine(studio.notice)
            }
            HStack(spacing: 10) {
                Text("全程离线。接力练习无需授权，自动确认。每项只留最近一次结果。").guideText(12)
                Spacer(minLength: 0)
                if !lab.readings.isEmpty {
                    Button("清除结果") { lab.clear() }.buttonStyle(PressStyle(.flat, compact: true)).disabled(
                        lab.running != nil)
                }
            }
        }
    }
    func row(_ kind: TrialReceipt.Kind, _ name: String, _ detail: String, _ rights: [Capability]) -> some View {
        let missing = rights.filter { !book.allowed.contains($0) }
        let current = lab.running == kind
        let busy = studio.working || studio.voice.live || studio.micCheck.active || book.requesting != nil
        return HStack(spacing: 14) {
            PalletIcon(
                kind == .split
                    ? "text.cursor" : kind == .relay ? "rectangle.stack" : kind == .window ? "macwindow" : "waveform",
                .tide, size: 38)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(name).rowTitle()
                    if kind == .relay {
                        Picker("接力顺序与变动", selection: Binding(get: { lab.selectedRoute }, set: { lab.choose($0) })) {
                            ForEach(WindowTrial.Route.allCases, id: \.self) { route in
                                Text(route.choice).tag(route)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 128)
                        .disabled(lab.running != nil || busy || studio.preview)
                        .accessibilityLabel("接力顺序与变动")
                    }
                    if let receipt = lab.lastResult(kind), !current {
                        Flag(receipt.passed ? "已通过" : "未通过", receipt.passed ? .lagoon : .sunset)
                        Text(String(format: "%.1f 秒", Double(receipt.durationMS) / 1000)).guideText(11.5)
                            .help(receipt.time.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if !current, let summary = lab.lastResult(kind)?.interruptionSummary {
                    Text(summary).guideText(12.5)
                } else {
                    Text(detail).guideText(12.5)
                }
                if !missing.isEmpty {
                    Text("需开启 " + missing.map(\.title).joined(separator: "、")).font(.system(size: 11.5))
                        .foregroundStyle(Color.sunset).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if current {
                Button("停止实测") { lab.cancel() }.buttonStyle(PressStyle(.stop, compact: true))
            } else {
                Button(kind == .split ? "测试补写" : kind == .relay ? "开始接力" : kind == .window ? "测试窗口" : "开始语音") {
                    studio.runLab(kind)
                }
                .buttonStyle(PressStyle(.tinted, compact: true)).disabled(
                    busy || !missing.isEmpty || studio.preview)
            }
        }
    }
}
