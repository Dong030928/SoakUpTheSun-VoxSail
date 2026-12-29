import MacBridge
import SailCore
import SwiftUI

struct LiveView: View {
    @ObservedObject var studio: Studio
    @ObservedObject var call: ScreenCall
    @ObservedObject var meter: UsageLog
    var body: some View {
        DuplexPane(studio: studio, call: call, access: studio.access, nav: studio.nav)
            .onAppear { meter.refresh() }
    }
}

struct CallDock: View {
    @ObservedObject var studio: Studio
    @ObservedObject var call: ScreenCall
    var body: some View {
        if call.operating {
            DuplexDock(studio: studio, call: call, nav: studio.nav)
        } else {
            remoteDock
        }
    }
    private var remoteDock: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "record.circle.fill").foregroundStyle(Color.danger)
                Text(call.state == .sharing ? "正在共享" : "连接中").font(.system(size: 14, weight: .semibold))
                Text(call.monitor?.label ?? "仅麦克风").lineLimit(1).foregroundStyle(Color.subtle)
                Spacer()
                Text(call.timeLabel).monospacedDigit()
                Button("结束") { call.stop() }.buttonStyle(PressStyle(.stop, compact: true))
            }
            if !call.caption.isEmpty {
                Text(call.caption).lineSpacing(4).font(.system(size: 14.5)).lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            } else if call.state == .connecting {
                Text(call.notice).guideText(13)
            } else {
                Text("请说「" + studio.preferences.listening.wake + "」，再说出你的问题。").guideText(13)
            }
            if let intent = call.intent { Text(intent.label).guideText(12) }
            HStack {
                Text(call.monitor == nil ? "仅麦克风" : "画面和麦克风").foregroundStyle(Color.sunset).font(
                    .system(size: 12))
                Spacer()
                if !call.draft.isEmpty {
                    Button("转为指令") { studio.useCallDraft() }.buttonStyle(PressStyle(.tinted, compact: true))
                        .help("结束共享，把这句话放进指令框，不会自动执行")
                }
                KeyCap(studio.key(.stop))
            }
        }.padding(15)
    }
}
