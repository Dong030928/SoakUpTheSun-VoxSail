import SailCore
import SwiftUI

struct TuningOptions: View {
    @Binding var options: ModelSettings
    var body: some View {
        if options.acceptsSocket {
            SwitchLine("同一任务复用 WebSocket", "同一次任务参考前一轮模型响应。停止、更换任务或长时间空闲时结束连接。", on: $options.tuning.socket)
                .onChange(of: options.tuning.socket) { _, enabled in if enabled { options.tuning.retryDelay = 0 } }
            if options.tuning.socket {
                OptionLine("续接长度上限", "预计超过时，重新发送当前状态和最近步骤，不续接旧图。") {
                    Picker("续接长度上限", selection: $options.tuning.contextLimit) {
                        ForEach([8000, 16000, 32000, 64000, 128000], id: \.self) { n in Text("\(n) token").tag(n) }
                    }.labelsHidden().frame(width: 153)
                }
            }
        }
        if !options.tuning.socket && options.streaming {
            OptionLine("等待首段回复", "超时后并行补发一次完整请求，分别计费。只采纳一份通过检查的方案。默认关闭。") {
                Picker("额外请求", selection: $options.tuning.retryDelay) {
                    Text("不补发").tag(0)
                    ForEach([1500, 2500, 5000, 10000], id: \.self) { n in Text("\(n) 毫秒").tag(n) }
                }.labelsHidden().frame(width: 153)
            }
            if options.tuning.retryDelay > 0 {
                NoteLine("同一画面可能发送两次。即使取消了较慢的请求，也可能产生费用。两次都占用任务和每日请求限额。", warning: true)
            }
        }
        if options.officialAPI {
            SwitchLine("快速服务", "只适用于支持 Fast 的模型。可能产生额外费用，请按对应价格填写单价。", on: $options.tuning.priority)
        }
        OptionLine("首次规划与后续推理", "左侧为第一轮，右侧为后续。模型不支持时请选「跟随模型」。") {
            HStack(spacing: 6) {
                effort("首次规划", $options.tuning.first)
                effort("后续推理", $options.tuning.subsequent)
            }
        }
    }
    private func effort(_ title: String, _ value: Binding<ThinkingLevel>) -> some View {
        Picker(title, selection: value) {
            ForEach(ThinkingLevel.allCases) { level in Text(level.name).tag(level) }
        }.labelsHidden().frame(width: 118).accessibilityLabel(title)
    }
}
