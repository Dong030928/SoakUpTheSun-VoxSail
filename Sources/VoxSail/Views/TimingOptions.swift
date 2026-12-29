import SailCore
import SwiftUI

struct TimingOptions: View {
    @Binding var timing: Cadence
    @LocalState private var expanded = false
    var body: some View {
        SettingsGroup("响应与等待") {
            SwitchLine("并行识别与流式执行", "自动操作时，模型写完一步就能核对并执行，后续动作逐个检查。关闭后等整份方案返回。逐步确认和只做指引仍按原方式处理。", on: $timing.pipeline)
            OptionLine("看屏方式", "任务期间短暂采集。自适应会按屏幕刷新率、画面大小、复制耗时和系统负载调整帧率。") {
                Picker("看屏方式", selection: captureSelection) {
                    Text("自适应").tag(-1)
                    Text("单次截图").tag(0)
                    ForEach(fixedRates, id: \.self) { v in Text("每秒 \(v) 帧").tag(v) }
                }.labelsHidden().frame(width: 145)
            }
            OptionLine("操作后等待", settlingHint) {
                Picker("操作后等待", selection: $timing.adaptiveSettling) {
                    Text("自适应").tag(true)
                    Text("手动").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 145)
            }
            OptionLine("连续聆听空闲时关闭", "仅在没有任务、指令和键鼠活动时计时。") {
                Picker("连续聆听空闲时关闭", selection: $timing.idleSeconds) {
                    Text("不自动关闭").tag(0)
                    ForEach([1, 5, 15, 30, 60, 120], id: \.self) { m in Text("\(m) 分钟").tag(m * 60) }
                }.labelsHidden().frame(width: 145)
            }
            Divider()
            DisclosureGroup("更多时间与指针设置", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 14) {
                    NoteLine("到达最长等待时间后会重新核对画面。每次点击前仍会检查目标。")
                    limits
                    Divider()
                    cursor
                    Divider()
                    OptionLine("标注跟随时长") {
                        Stepper("\(timing.trackingSeconds) 秒", value: $timing.trackingSeconds, in: 10...600, step: 10)
                    }
                    OptionLine("等待屏幕变化的时限") {
                        Stepper("\(timing.watchSeconds) 秒", value: $timing.watchSeconds, in: 1...600, step: 5)
                    }
                    OptionLine("提醒模型核对进度", "按实际操作轮次计数。同一份计划中的连续操作只算一轮。") {
                        Picker("提醒间隔", selection: $timing.reminderSteps) {
                            Text("不提醒").tag(0)
                            ForEach([5, 10, 20, 40, 60, 100], id: \.self) { v in Text("每 \(v) 轮").tag(v) }
                        }.labelsHidden().frame(width: 145)
                    }
                    HStack {
                        Spacer()
                        Button("恢复默认时间与指针设置") { timing = Cadence() }.buttonStyle(PressStyle(.quiet, compact: true))
                    }
                }.padding(.top, 12).padding(.leading, 6)
            }.font(.system(size: 14, weight: .medium))
        }
    }
    private var fixedRates: [Int] {
        let choices = [15, 30, 60]
        if timing.fps == 0 || choices.contains(timing.fps) { return choices }
        return (choices + [timing.fps]).sorted()
    }
    private var captureSelection: Binding<Int> {
        Binding(get: { timing.adaptiveCapture ? -1 : timing.fps }, set: { choice in
            if choice == -1 { timing.adaptiveCapture = true }
            else { timing.fps = choice }
        })
    }
    private var settlingHint: String {
        if !timing.adaptiveSettling { return "使用下方的静止时间、首次变化等待和最长等待设置。" }
        if !timing.pipeline || timing.fps == 0 { return "开启并行执行和连续采集后生效。当前使用下方的手动设置。" }
        return "自动操作时，根据同一窗口的响应调整等待。看不到变化时仍按设定时间等待。舒缓模式使用手动设置。"
    }
    @ViewBuilder var limits: some View {
        number(timing.adaptiveSettling ? "常规静止时间" : "连续静止", value: $timing.calmMS, bounds: 100...900, by: 25)
        number("等待第一次变化", value: $timing.firstMS, bounds: timing.calmMS...1800, by: 25)
        number("最长等待稳定", value: $timing.deadlineMS, bounds: timing.firstMS...5000, by: 50)
    }
    @ViewBuilder var cursor: some View {
        OptionLine("指针直径") {
            Stepper("\(timing.pointerDiameter) 点", value: $timing.pointerDiameter, in: 14...60, step: 2)
        }
        number("鼠标静止后再操作", value: $timing.pointerRestMS, bounds: 25...500, by: 25)
        number("等待鼠标静止的时限", value: $timing.pointerLimitMS, bounds: timing.pointerRestMS...5000, by: 100)
    }
    func number(_ label: String, value: Binding<Int>, bounds: ClosedRange<Int>, by: Int) -> some View {
        OptionLine(label) {
            Stepper("\(value.wrappedValue) 毫秒", value: value, in: bounds, step: by)
        }
    }
}
