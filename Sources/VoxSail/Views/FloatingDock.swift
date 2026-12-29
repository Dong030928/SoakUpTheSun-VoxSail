import MacBridge
import SailCore
import SwiftUI

enum FloatKind: Equatable {
    case composer, voice, standby, working, answer, marks, edit, live
    var width: CGFloat {
        switch self {
        case .composer: return 476
        case .standby: return 264
        case .marks: return 306
        case .voice: return 398
        case .live: return 376
        case .edit: return 476
        case .working, .answer: return 442
        }
    }
    var takesFocus: Bool { self == .composer || self == .edit }
}

struct FloatingDock: View {
    @ObservedObject var studio: Studio
    @ObservedObject var nav: Navigator
    @ObservedObject var voice: VoiceInput
    var kind: FloatKind
    var body: some View {
        Group {
            switch kind {
            case .live: CallDock(studio: studio, call: studio.call)
            case .composer: compose
            case .voice, .standby: recording
            case .working, .answer: progress
            case .marks: marks
            case .edit: MarkInspector(studio: studio, nav: nav)
            }
        }.frame(width: kind.width)
            .foregroundStyle(Color.heading).tint(Color.tide)
            .font(.system(size: 13))
            .card(corner: 17, fill: .paper, line: Color.tide.opacity(0.21))
    }
    private var compose: some View {
        VStack(spacing: 11) {
            if nav.phase == .question { Text(nav.status).lineLimit(2) }
            if !nav.parked.isEmpty { returnMenu }
            CommandBox(studio: studio, voice: voice, floating: true)
            VoiceOptions(studio: studio)
            if !studio.notice.isEmpty { NoteLine(studio.notice, warning: true) }
        }.padding(13)
    }
    private var returnMenu: some View {
        Menu {
            ForEach(nav.parked) { task in
                Button {
                    studio.chooseTask(task)
                } label: {
                    let name = task.nickname ?? String(task.title.filter { !$0.isNewline }.prefix(24))
                    let role = task.readOnly ? "核对" : "切回"
                    let order = nav.taskChoices.position(of: task).map { $0 + " · " } ?? ""
                    Label(
                        "\(role) \(task.number) · \(order)\(name)   \(task.app) · \(task.progress)",
                        systemImage: task.readOnly ? "checkmark.rectangle" : "arrow.uturn.left")
                }
            }
        } label: {
            Label("暂存 \(nav.parked.count)", systemImage: "rectangle.stack")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.tide)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("按编号找回未完成的任务。已发出的最后一步只核对结果。")
        .accessibilityLabel("暂存的 \(nav.parked.count) 个任务")
        .disabled(voice.live || studio.preparing || studio.call.active || studio.lab.running != nil)
    }
    @ViewBuilder private var recording: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 11) {
                if kind == .standby {
                    Image(systemName: "mic.fill").foregroundStyle(Color.lagoon)
                } else {
                    VoicePulse(level: voice.level, active: voice.phase == .hearing)
                }
                Text(voice.message).foregroundStyle(Color.bodyInk).font(.system(size: 13, weight: .medium)).lineLimit(2)
                Spacer(minLength: 0)
                if !voice.continuous && voice.phase == .hearing && voice.style != .hold {
                    CircleButton(symbol: "checkmark", title: "说完了", color: .tide, size: 28) { voice.finish() }
                }
                CircleButton(symbol: "stop.fill", title: "关闭麦克风", color: .danger, size: 28) { voice.cancel() }
            }
            if !voice.draft.isEmpty { Text(voice.draft).font(.system(size: 15)).lineLimit(3).lineSpacing(2) }
            if let row = studio.suggestedReturn { ReturnHint(task: row) }
        }.padding(.horizontal, 15).padding(.vertical, kind == .standby ? 10 : 14)
    }
    private var marks: some View {
        HStack(spacing: 9) {
            Image(systemName: "pencil.tip").foregroundStyle(Color.tide)
            Text("\(nav.ink.visible.count) 处标注").font(.system(size: 13, weight: .medium))
            Spacer(minLength: 0)
            Button("调整") {
                studio.editingMarks = true
                studio.refresh()
            }.buttonStyle(PressStyle(.quiet, compact: true))
            Button("清除") { nav.clearInk() }.buttonStyle(PressStyle(.tinted, compact: true))
            CircleButton(symbol: "chevron.down", title: "收起工具栏", size: 24) {
                studio.hiddenFeedback = true
                studio.uiRefresh?()
            }
        }.padding(.horizontal, 13).padding(.vertical, 10)
    }
    private var currentTitle: String {
        if studio.preparing { return "准备连接" }
        if !studio.notice.isEmpty { return "需要留意" }
        return nav.phaseTitle
    }
    private var promptText: String {
        if studio.preparing { return "正在读取模型配置…" }
        if !studio.notice.isEmpty { return studio.notice }
        if let prompt = nav.checkpoint {
            if case .text(let input) = prompt.item.action { return "输入「\(input)」" }
            if case .paint = prompt.item.action { return prompt.why }
            if let label = prompt.item.target {
                switch prompt.item.action {
                case .click(_, let press): return press.title + "「\(label)」"
                case .hover: return "指向「\(label)」"
                default: break
                }
            }
            return prompt.item.action.label
        }
        return nav.status
    }
    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                SailMark().frame(width: 24, height: 24)
                Text(currentTitle).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(studio.notice.isEmpty ? nav.phase.tint : Color.sunset)
                if !nav.currentApp.isEmpty, studio.notice.isEmpty {
                    Text("·  \(nav.currentApp)").lineLimit(1).font(.system(size: 12.5)).foregroundStyle(Color.subtle)
                }
                Spacer(minLength: 0)
                if nav.trip?.requests ?? 0 > 0 { Image(systemName: "cloud").foregroundStyle(Color.sunset).help("模型任务") }
                if voice.continuous {
                    CircleButton(symbol: "mic.fill", title: "停止连续聆听", color: .lagoon, size: 24) { voice.cancel() }
                }
                if !nav.phase.active && !studio.preparing {
                    CircleButton(symbol: "xmark", title: "收起结果", size: 23) {
                        studio.notice = ""
                        studio.hiddenFeedback = true
                        studio.refresh()
                    }
                }
            }
            if !promptText.isEmpty {
                if promptText.count > 90 || promptText.contains("\n") {
                    ScrollView {
                        Text(promptText).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            .lineSpacing(4)
                    }
                    .frame(height: 130)
                } else {
                    Text(promptText).font(.system(size: 14, weight: .medium)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let prompt = nav.checkpoint {
                Text(prompt.why + (prompt.monitor.label.isEmpty ? "" : "  ·  " + prompt.monitor.label))
                    .guideText(12)
                if case .text(let text) = prompt.item.action, text.count > 80 {
                    Text("共 \(text.count) 个字符，请滚动核对全部内容。").guideText(12)
                }
            } else if !nav.preview.isEmpty {
                Text(nav.preview).font(.system(size: 12.5)).foregroundStyle(Color.subtle).lineLimit(1)
            }
            if let pressed = nav.held {
                HStack {
                    Label("正在按住 " + pressed.label + " · 最多 8 秒", systemImage: "hand.point.up.left")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.sunset)
                    Spacer()
                    Button("立即松开") { studio.stop() }.buttonStyle(PressStyle(.stop, compact: true))
                }
            }
            if nav.inserted > 0 {
                Text("已输入 \(nav.inserted) 个字符").font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
            MemoryStrip(nav: nav, compact: true)
            HStack(spacing: 8) {
                if studio.preparing {
                    Button("取消") { studio.stop() }.buttonStyle(PressStyle(.stop, compact: true))
                } else if nav.phase.active {
                    RunButtons(nav: nav, stop: studio.stop)
                    if nav.phase == .question {
                        Button("补充说明") { studio.toggleComposer() }.buttonStyle(PressStyle(.strong, compact: true))
                    }
                    Spacer(minLength: 0)
                    if nav.phase == .approval || nav.phase == .guiding {
                        KeyCap(studio.key(.approve))
                    } else {
                        KeyCap(studio.key(.stop))
                    }
                } else {
                    if !nav.ink.visible.isEmpty {
                        Button("调整标注") {
                            studio.editingMarks = true
                            studio.refresh()
                        }.buttonStyle(PressStyle(.tinted, compact: true))
                        Button("清除") { nav.clearInk() }.buttonStyle(PressStyle(.quiet, compact: true))
                    } else if nav.status.contains("权限") || studio.notice.contains("权限") {
                        Button("检查权限") { studio.open(.access) }.buttonStyle(PressStyle(.tinted, compact: true))
                    } else {
                        Button("打开实时对话") { studio.open(.live) }.buttonStyle(PressStyle(.quiet, compact: true))
                    }
                    Spacer()
                    Button("新指令") { studio.toggleComposer() }.buttonStyle(PressStyle(.tinted, compact: true))
                }
            }
        }.padding(16)
    }
}

struct MarkInspector: View {
    @ObservedObject var studio: Studio
    @ObservedObject var nav: Navigator
    @LocalState private var id = ""
    @LocalState private var words = ""
    @LocalState private var message = ""
    var mark: OverlayItem? { nav.ink.visible.first(where: { $0.id == id }) ?? nav.ink.visible.first }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("调整标注").rowTitle()
                Spacer()
                Picker("对象", selection: $id) {
                    ForEach(Array(nav.ink.visible.enumerated()), id: \.element.id) { n, item in
                        Text("\(n+1) · " + String(item.pin.caption.nilIfEmpty?.prefix(18) ?? "图形")).tag(item.id)
                    }
                }.labelsHidden().frame(maxWidth: 190)
                CircleButton(symbol: "xmark", title: "关闭", size: 24) { close() }
            }
            if let mark {
                TextField("说明文字", text: $words, axis: .vertical).lineLimit(1...5).inputShell()
                    .onSubmit { save(mark, done: false) }
                swatches(mark)
                HStack(spacing: 10) {
                    Text("字号").foregroundStyle(Color.subtle)
                    Picker("字号", selection: Binding(
                        get: { mark.pin.lettering },
                        set: { edit(.style(id: mark.id, color: nil, size: $0, background: nil)) })
                    ) {
                        ForEach(LetterSize.allCases, id: \.self) { size in
                            Text(size.compactLabel)
                                .accessibilityLabel(Text(size.optionLabel)).tag(size)
                        }
                    }.pickerStyle(.segmented).frame(width: 218).labelsHidden()
                        .help(mark.pin.lettering.optionLabel)
                    Spacer(minLength: 0)
                    backplate(mark)
                }
                HStack(spacing: 9) {
                    Text("位置").foregroundStyle(Color.subtle)
                    ForEach(["left", "up", "down", "right"], id: \.self) { dir in
                        CircleButton(symbol: "arrow." + dir, title: "移动标注") {
                            let dx: Double = dir == "left" ? -12 : dir == "right" ? 12 : 0
                            let dy: Double = dir == "up" ? -12 : dir == "down" ? 12 : 0
                            let center = mark.pin.area.center
                            let p = Spot(
                                center.x + dx / mark.monitor.bounds.width, center.y + dy / mark.monitor.bounds.height)
                            edit(.relocate(id: mark.id, center: p.clamped()))
                        }
                    }
                    Spacer()
                    Button("移除") {
                        nav.clearInk(mark.id)
                        reset()
                    }.buttonStyle(PressStyle(.stop, compact: true))
                    Button("保存") { save(mark, done: true) }.buttonStyle(PressStyle(.strong, compact: true))
                }
                if !message.isEmpty { NoteLine(message, warning: true) }
            }
        }.padding(17).onAppear { reset() }.onChange(of: id) { _, _ in reset() }
    }
    private func swatches(_ mark: OverlayItem) -> some View {
        HStack(spacing: 7) {
            ForEach(InkColor.families, id: \.title) { group in
                if group.colors.first != .auto { Divider().frame(height: 16) }
                HStack(spacing: 5) {
                    ForEach(group.colors, id: \.self) { ink in
                        let selected = mark.pin.ink == ink
                        Button {
                            edit(.style(id: mark.id, color: ink, size: nil, background: nil))
                        } label: {
                            Circle().fill(ink.color).frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(Color.heading.opacity(0.32), lineWidth: 0.75))
                                .overlay {
                                    if selected || ink == .auto {
                                        Image(systemName: selected ? "checkmark" : "wand.and.stars")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(ink.letterColor.color)
                                    }
                                }
                        }.buttonStyle(.plain)
                            .help(group.title + " · " + ink.paletteLabel)
                            .accessibilityLabel(Text(group.title + "，" + ink.paletteLabel))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func backplate(_ mark: OverlayItem) -> some View {
        let selected = mark.pin.plate ?? .auto
        let name = mark.pin.background ? selected.backgroundLabel : "无"
        return Menu {
            Button(mark.pin.background ? "无底色" : "✓ 无底色") {
                edit(.style(id: mark.id, color: nil, size: nil, background: false))
            }
            ForEach(InkColor.families, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.colors, id: \.self) { ink in
                        let label = ink.backgroundLabel
                        Button((mark.pin.background && selected == ink ? "✓ " : "") + label) {
                            edit(.style(id: mark.id, color: nil, size: nil, background: true, plate: ink))
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if mark.pin.background { Circle().fill(mark.pin.plateInk.color).frame(width: 10, height: 10) }
                Text("底色 " + name)
            }
        }.frame(width: 135)
    }

    private func reset() {
        id = mark?.id ?? ""
        words = mark?.pin.caption ?? ""
        message = ""
    }
    private func close() {
        studio.editingMarks = false
        studio.refresh()
    }
    private func save(_ mark: OverlayItem, done: Bool) {
        edit(.caption(id: mark.id, line: nil, value: words))
        if message.isEmpty && done { close() }
    }
    private func edit(_ value: AnnotationChange) {
        do {
            try nav.editInk(value)
            message = ""
        } catch { message = error.localizedDescription }
    }
}
