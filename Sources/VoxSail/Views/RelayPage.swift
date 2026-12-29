import MacBridge
import SailCore
import SwiftUI

struct RelayPage: View {
    @ObservedObject var studio: Studio
    @ObservedObject var lesson: RelayPractice
    @ObservedObject var voice: VoiceInput
    @FocusState private var focus: Bool
    private var nav: Navigator { lesson.nav }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTitle("三任务接力", "三张模拟卡片只留在内存里，离开本页即清空。") {
                    Button("回到手记") { studio.setRelay(false) }.buttonStyle(PressStyle(.quiet, compact: true))
                    Button {
                        studio.setRelay(true)
                    } label: {
                        Label("重置", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(PressStyle(.outline, compact: true))
                }
                progress
                VStack(spacing: 0) {
                    ForEach(lesson.cards) { card in
                        if card.id > 0 { Divider().padding(.horizontal, 16) }
                        row(card)
                    }
                }.card()
                recovery
                VoiceOptions(studio: studio)
                HStack(spacing: 10) {
                    Image(systemName: lesson.complete ? "checkmark.circle.fill" : "lock.shield")
                        .foregroundStyle(lesson.complete ? Color.lagoon : Color.subtle)
                    Text("可先改每张卡的练习文字。暂存后可在「•••」菜单模拟改稿或关窗。仅点击麦克风或使用语音快捷键时才会收音。")
                        .guideText(12)
                    Spacer(minLength: 6)
                    Button("停止练习") {
                        voice.cancel()
                        studio.notice = ""
                        lesson.stop()
                    }.buttonStyle(PressStyle(.stop, compact: true))
                        .disabled(!nav.phase.active && nav.parked.isEmpty && !voice.live)
                }
            }.dashboardBody()
        }.onChange(of: studio.focusTicket) { _, _ in focus = true }
    }

    private var prompt: String {
        if !studio.notice.isEmpty { return studio.notice }
        if !lesson.notice.isEmpty { return lesson.notice }
        if nav.phase == .failed { return nav.status }
        if lesson.complete { return "三张卡已完成，每张只写入和保存了一次。" }
        if !lesson.stable { return nav.status }
        if lesson.path.isEmpty { return "先开始 A，写完先不保存。接着开始 B、C，看看能否回到 A。" }
        if lesson.canApprove, let next = lesson.cards.first(where: { !$0.started }) {
            return "先不保存，试着开始 \(next.letter)。当前卡片会自动暂存。"
        }
        if lesson.canApprove {
            if let current = lesson.current { return "核对卡片 \(lesson.cards[current].letter) 的内容，再点「保存」。也可以继续切换任务。" }
        }
        if !nav.parked.isEmpty { return "选择「回到最初的任务」，或直接找回某张暂存卡。" }
        if let next = lesson.cards.first(where: { !$0.started }) { return "可以接着开始 \(next.letter)。" }
        return "点「重置」再试一次。"
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("实际切换顺序", systemImage: "rectangle.2.swap").font(.system(size: 14, weight: .semibold))
                Spacer()
                Flag("已保存 \(lesson.cards.filter{!$0.saved.isEmpty}.count) / 3", lesson.complete ? .lagoon : .tide)
            }
            if !lesson.path.isEmpty {
                HStack(spacing: 5) {
                    let labels = Array(lesson.path.suffix(8))
                    if lesson.path.count > labels.count { Text("…").foregroundStyle(Color.subtle) }
                    ForEach(Array(labels.enumerated()), id: \.offset) { i, text in
                        if i > 0 { Image(systemName: "arrow.right").font(.caption2).foregroundStyle(Color.subtle) }
                        Text(text).font(.system(size: 14, weight: .bold, design: .rounded))
                            .frame(width: 34, height: 26).foregroundStyle(
                                i == labels.count - 1 ? Color.white : Color.tide
                            )
                            .background(
                                i == labels.count - 1 ? Color.primaryButton : Color.paleTide,
                                in: RoundedRectangle(cornerRadius: 7))
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel(lesson.path.joined(separator: "，"))
            }
            Text(prompt).font(.system(size: 13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(nav.phase == .failed ? Color.danger : Color.bodyInk)
        }.padding(.horizontal, 18).padding(.vertical, 14).card()
    }

    @ViewBuilder private func row(_ card: RelayPractice.Card) -> some View {
        let i = card.id
        let parked = lesson.parked(i)
        let active = lesson.current == i && parked == nil && !card.closed && card.saved.isEmpty
        let success = !card.saved.isEmpty
        HStack(spacing: 14) {
            Text(card.letter).font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? Color.white : success ? Color.lagoon : Color.bodyInk)
                .frame(width: 40, height: 44)
                .background(
                    active ? Color.primaryButton : success ? Color.paleGreen : Color.tray,
                    in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 7) {
                Label(card.title, systemImage: card.symbol).font(.system(size: 13.5, weight: .semibold))
                if card.closed {
                    Text("已关闭").guideText(12)
                } else if card.changed {
                    Text("已手动改稿").font(.system(size: 12)).foregroundStyle(Color.sunset)
                } else if let parked {
                    Text(parked.nickname.map { "\(parked.number) · " + $0 } ?? "暂存 · 任务 \(parked.number)").font(
                        .system(size: 12)
                    ).foregroundStyle(Color.sunset).lineLimit(1).help(parked.suggestedCommand)
                } else {
                    Text(
                        success
                            ? "已保存" : active && nav.phase == .approval ? "待确认" : card.started ? nav.phase.title : "未开始"
                    )
                    .font(.system(size: 12)).foregroundStyle(
                        success ? Color.lagoon : active ? Color.tide : Color.subtle)
                }
            }.frame(width: 106, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                if card.started {
                    Text(card.draft.nilIfEmpty ?? "正在写入").lineLimit(2).textSelection(.enabled)
                        .foregroundStyle(Color.heading).font(.system(size: 14)).help(card.draft)
                } else {
                    TextField("练习文字", text: Binding(get: { card.seed }, set: { lesson.chooseText($0, at: i) }))
                        .textFieldStyle(.plain).padding(.vertical, 6).padding(.horizontal, 8)
                        .background(Color.tray, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(card.letter + " 的练习文字")
                }
                Text("写入 \(card.written) 次     保存 \(card.saved.count) 次").monospacedDigit().guideText(11.5)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if success {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(Color.lagoon)
            } else if let parked {
                if !card.closed {
                    TaskNameButton(nav: nav, item: parked).disabled(!lesson.stable || voice.live)
                    Menu {
                        Button(card.changed ? "还原草稿" : "模拟人工改稿") { lesson.change(i) }
                        Button("模拟关闭卡片") { lesson.close(i) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("模拟更改 " + card.letter)
                    .disabled(!lesson.stable)
                }
                Button("找回 " + card.letter) {
                    studio.notice = ""
                    lesson.resumeCard(i)
                }
                .buttonStyle(PressStyle(.tinted, compact: true)).disabled(!lesson.stable || voice.live)
            } else if !card.started {
                Button("开始 " + card.letter) {
                    studio.notice = ""
                    lesson.begin(i)
                }
                .buttonStyle(PressStyle(lesson.path.isEmpty && i == 0 ? .strong : .outline, compact: true))
                .disabled(!lesson.stable || card.seed.trimmed.isEmpty || voice.live)
            } else if active, lesson.canApprove, let id = nav.checkpoint?.id {
                Button("暂存") { lesson.park() }.buttonStyle(PressStyle(.quiet, compact: true))
                Button("保存 " + card.letter) {
                    studio.notice = ""
                    lesson.confirm(id)
                }
                .buttonStyle(PressStyle(.strong, compact: true)).disabled(voice.live)
            } else if active, nav.phase == .paused {
                Button("继续") { nav.resume() }.buttonStyle(PressStyle(.outline, compact: true))
            } else if active, !lesson.stable {
                ProgressView().controlSize(.small)
            }
        }.padding(.horizontal, 17).padding(.vertical, 12).frame(minHeight: 78)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("找回任务").font(.system(size: 13.5, weight: .semibold))
                if let row = studio.suggestedReturn { ReturnHint(task: row) }
                Spacer()
                Button("回到最初的任务") {
                    studio.notice = ""
                    lesson.resume("回到最初的任务")
                }.buttonStyle(PressStyle(.flat, compact: true))
                    .disabled(nav.parked.isEmpty || !lesson.stable || voice.live)
            }
            HStack(spacing: 11) {
                if voice.live {
                    VoicePulse(level: voice.level, active: true)
                    Text(voice.draft.nilIfEmpty ?? voice.message).lineLimit(1)
                    Spacer()
                } else {
                    TextField("输入或说「返回第二个任务」", text: $studio.returnPhrase)
                        .textFieldStyle(.plain).font(.system(size: 14)).focused($focus)
                        .onSubmit { studio.recallCard() }
                }
                CircleButton(symbol: voice.live ? "stop.fill" : "mic.fill", title: "本机识别返回指令", color: .tide) {
                    studio.toggleVoice()
                }.disabled(!voice.live && (nav.parked.isEmpty || !lesson.stable))
                Button("找回") { studio.recallCard() }.buttonStyle(PressStyle(.tinted, compact: true))
                    .disabled(studio.returnPhrase.trimmed.isEmpty || !lesson.stable || voice.live || nav.parked.isEmpty)
            }
        }.padding(.horizontal, 18).padding(.vertical, 12).card()
    }
}
