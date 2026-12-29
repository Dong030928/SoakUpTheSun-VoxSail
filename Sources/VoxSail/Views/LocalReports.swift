import SailCore
import SwiftUI

struct LocalReports: View {
    @ObservedObject var studio: Studio
    @ObservedObject var archive: ReportArchive
    @LocalState private var expanded = false
    @LocalState private var ask = false
    @LocalState private var clear = false
    @LocalState private var count = 8
    private var completed: Int { archive.rows.filter { $0.outcome == TravelPhase.finished.rawValue }.count }
    private var summary: String {
        if archive.rows.isEmpty { return studio.preferences.reporting.enabled ? "已开启" : "未开启" }
        return "已完成 \(completed) / \(archive.rows.count)"
    }
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                SwitchLine(
                    "在这台 Mac 上保留统计", "记录时间、模式、结果、步数、请求次数和耗时。默认关闭，始终不保存画面和录音。", on: $studio.preferences.reporting.enabled
                )
                .disabled(studio.working)
                if studio.preferences.reporting.enabled {
                    SwitchLine(
                        "同时保存指令文字", "含口述及补充说明，可能包含隐私。关闭后清除已存的指令文字。",
                        on: Binding(
                            get: { studio.preferences.reporting.saveGoal },
                            set: { enable in
                                if enable { ask = true } else { studio.preferences.reporting.saveGoal = false }
                            }
                        )
                    ).disabled(studio.working)
                    OptionLine("保留期限与容量", "超过任一上限时，先清理最早的统计。") {
                        HStack(spacing: 18) {
                            Stepper(
                                "\(studio.preferences.reporting.days) 天", value: $studio.preferences.reporting.days,
                                in: 1...90)
                            Stepper(
                                "\(studio.preferences.reporting.megabytes) MB",
                                value: $studio.preferences.reporting.megabytes, in: 1...16)
                        }
                    }.disabled(studio.working)
                } else if !archive.rows.isEmpty {
                    NoteLine("已停止新增统计。已保存的数字会按原期限清理，也可以立即清除。")
                }
                if !archive.warning.isEmpty { NoteLine(archive.warning, warning: true) }
                if !archive.rows.isEmpty {
                    Divider()
                    ForEach(archive.rows.prefix(count)) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 14) {
                                Text(entry.date, format: Date.FormatStyle().month().day().hour().minute())
                                Text(entry.practice ? "练习" : entry.mode.title)
                                Text(entry.title)
                                Spacer()
                                Text("\(entry.steps) 步  ·  \(entry.requests) 次请求")
                                Text(String(format: "%.2f 秒", Double(entry.durationMS) / 1000)).monospacedDigit()
                            }.font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                            if let input = entry.request { Text(input).lineLimit(2).textSelection(.enabled) }
                        }
                    }
                    HStack {
                        if count < archive.rows.count {
                            Button("查看更多") { count += 16 }.buttonStyle(PressStyle(.flat, compact: true))
                        }
                        Spacer()
                        Button("清空本机统计") { clear = true }.buttonStyle(PressStyle(.outline, compact: true)).disabled(
                            studio.working)
                    }
                }
            }.padding(.top, 14).padding(.leading, 6)
        } label: {
            HStack {
                Label("本机统计", systemImage: "chart.bar").font(.system(size: 14, weight: .medium))
                Spacer()
                Text(summary).guideText(12)
            }
        }.padding(.horizontal, 18).padding(.vertical, 15).card(corner: 14)
            .alert("在磁盘上保存指令？", isPresented: $ask) {
                Button("取消", role: .cancel) {}
                Button("允许保存指令") { studio.preferences.reporting.saveGoal = true }
            } message: {
                Text("今后的指令与补充说明将以明文写入本机统计，包括口述内容。每次最多保留 1,200 个字。请勿在指令中包含密码或其他隐私。")
            }
            .alert("清空本机统计？", isPresented: $clear) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) { archive.purge() }
            } message: {
                Text("将移除磁盘中的统计和已保存的指令。当前窗口中的会话详情和费用记录不受影响。")
            }
    }
}
