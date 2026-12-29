import MacBridge
import SailCore
import SwiftUI

struct PracticePage: View {
    @ObservedObject var studio: Studio
    @ObservedObject var nav: Navigator
    @ObservedObject var notebook: PracticeSurface
    @FocusState private var focus: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                PageTitle("离线练习", "所有操作只发生在下方手记里，随时可以重置。") {
                    Button {
                        studio.setRelay(true)
                    } label: {
                        Label("三任务接力", systemImage: "rectangle.stack")
                    }.buttonStyle(PressStyle(.tinted, compact: true)).disabled(nav.phase.active || studio.voice.live)
                    Button {
                        studio.chooseLesson(studio.lessonInfo)
                    } label: {
                        Label("重置练习", systemImage: "arrow.counterclockwise")
                    }.buttonStyle(PressStyle(.outline, compact: true))
                }
                HStack(spacing: 6) {
                    ForEach(PracticeLesson.all) { choice in
                        Button {
                            studio.chooseLesson(choice)
                        } label: {
                            let selected = studio.lesson == choice.id
                            HStack(spacing: 6) {
                                Image(systemName: choice.symbol).font(.system(size: 12.5, weight: .medium))
                                Text(choice.title).font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                            }.lineLimit(1)
                                .foregroundStyle(selected ? Color.tide : .bodyInk).frame(
                                    maxWidth: .infinity, minHeight: 35
                                )
                                .background(
                                    selected ? Color.paleTide : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(4).card(corner: 13)
                PracticeInput(studio: studio, nav: nav, voice: studio.voice, focus: $focus)
                VoiceOptions(studio: studio)
                GeometryReader { proxy in
                    let scale = min(proxy.size.width / 720, proxy.size.height / 386)
                    NotebookScene(studio: studio, nav: nav, desk: notebook)
                        .frame(width: 720, height: 386)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .scaleEffect(scale, anchor: .topLeading)
                }.aspectRatio(720.0 / 386, contentMode: .fit).frame(maxWidth: 840)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: nav.phase == .ready ? "lightbulb" : nav.phase.symbol)
                        .foregroundStyle(nav.phase == .ready ? Color.subtle : nav.phase.tint)
                    Text(status).font(.system(size: 13.5)).foregroundStyle(
                        nav.phase == .failed ? Color.danger : .bodyInk
                    )
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !nav.ink.visible.isEmpty {
                        Button("清除标注") { nav.clearInk() }.buttonStyle(.plain).foregroundStyle(Color.tide)
                    }
                }.padding(.horizontal, 2)
            }.dashboardBody()
        }.onChange(of: studio.focusTicket) { _, _ in focus = true }
    }
    var status: String {
        if !studio.notice.isEmpty { return studio.notice }
        if let current = nav.checkpoint {
            if nav.phase == .guiding { return "请点按「\(current.item.target ?? "标记位置")」，我会在操作后给出下一个指引。" }
            if nav.phase == .approval { return "\(current.item.reason) · \(current.why)" }
        }
        if nav.phase != .ready { return nav.status + (notebook.banner.isEmpty ? "" : "  " + notebook.banner) }
        if !notebook.banner.isEmpty { return notebook.banner }
        switch studio.lesson {
        case 1: return "点「开始练习」后，观察声帆如何点按、输入并保存一篇手记。"
        case 2: return "这一关由你动手。请按蓝绿色光圈的提示完成三次点按。"
        case 3: return "先看清拖动的起点与终点，确认后会把手记放进归档。"
        case 4: return "体验在画面上圈出目标。你可以改写指令，试着标注其他手记。"
        default: return "这项练习预选逐步确认。自动操作会直接完成模拟发送，不会联系任何人。"
        }
    }
}
struct PracticeInput: View {
    @ObservedObject var studio: Studio
    @ObservedObject var nav: Navigator
    @ObservedObject var voice: VoiceInput
    var focus: FocusState<Bool>.Binding
    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 11) {
                if voice.live {
                    VoicePulse(level: voice.level, active: true)
                    Text(voice.draft.nilIfEmpty ?? voice.message).lineLimit(1)
                    Spacer()
                } else {
                    TextField("试试「点击『新建手记』」", text: $studio.exerciseText)
                        .textFieldStyle(.plain).font(.system(size: 15)).focused(focus)
                        .onSubmit { studio.runExercise(reset: false) }
                }
                CircleButton(symbol: voice.live ? "stop.fill" : "mic.fill", title: "练习语音指令", color: .tide) {
                    studio.toggleVoice()
                }
            }
            HStack(spacing: 8) {
                ModeControl(choice: $studio.exerciseMode, small: true).disabled(nav.phase.active)
                Spacer()
                if nav.phase.active {
                    Flag(nav.phase.title, nav.phase.tint)
                    RunButtons(nav: nav) { nav.stop() }
                } else {
                    Button("在当前画面运行") { studio.runExercise(reset: false) }.buttonStyle(
                        PressStyle(.quiet, compact: true)
                    )
                    .help("保持画面不变，运行上面的指令")
                    Button {
                        studio.runExercise(reset: true)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 10))
                            Text(nav.trip == nil ? "开始练习" : "再练一次")
                        }
                    }.buttonStyle(PressStyle(.strong, compact: true))
                }
            }
        }.padding(.horizontal, 15).padding(.vertical, 12).card(corner: 14)
    }
}

struct NotebookScene: View {
    @ObservedObject var studio: Studio
    @ObservedObject var nav: Navigator
    @ObservedObject var desk: PracticeSurface
    @LocalState private var dropTarget: String?
    @FocusState private var editing: Bool
    let paper = Color(0xFFFEFC)
    let sea = Color(0x157F78)
    let ink = Color(0x253D48)
    let guide = Color(0x637D88)
    var body: some View {
        ZStack(alignment: .topLeading) {
            Beach()
            RoundedRectangle(cornerRadius: 13, style: .continuous).fill(paper)
                .frame(width: 680, height: 328).shadow(color: Color(0x174356).opacity(0.19), radius: 14, y: 8)
                .position(x: 360, y: 205)
            if desk.page == .list {
                shelf
                rows
            } else {
                editor
            }
            chrome
            if desk.page == .sharing { share }
            InkLayer(nav: nav, screenID: PracticeSurface.display.id, compact: true)
        }.frame(width: 720, height: 386)
            .environment(\.colorScheme, .light)
            .foregroundStyle(ink)
            .onChange(of: desk.page) { _, page in if page == .editor { editing = true } }
    }

    var chrome: some View {
        Group {
            HStack(spacing: 5) {
                ForEach([0xFF796A, 0xF8C456, 0x53C993], id: \.self) { c in
                    Circle().fill(Color(UInt32(c))).frame(width: 9, height: 9)
                }
            }.position(x: 57, y: 23)
            HStack(spacing: 7) {
                Image(systemName: "book.closed.fill")
                Text("晴屿手记").font(.system(size: 12.8, weight: .semibold))
            }.foregroundStyle(Color(0x284556)).position(x: 360, y: 23)
            HStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text("本机练习").font(.system(size: 11.5, weight: .medium))
            }.foregroundStyle(Color(0x375C67)).position(x: 654, y: 23)
        }.allowsHitTesting(false)
    }
    var shelf: some View {
        Group {
            UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 13)
                .fill(Color(0xF1F8F6)).frame(width: 172, height: 328).position(x: 106, y: 205)
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Color(0xD1E9E6)).frame(width: 36, height: 36)
                    Image(systemName: "sailboat.fill").font(.system(size: 18)).foregroundStyle(sea)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("海边的夏天").font(.system(size: 14, weight: .semibold))
                    Text("\(desk.entries.count) 篇手记").font(.system(size: 11.5)).foregroundStyle(guide)
                }
            }.frame(width: 140, alignment: .leading).position(x: 106, y: 85)
            hit("新建手记") {
                Label("新建手记", systemImage: "plus").font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.white)
                    .background(sea, in: RoundedRectangle(cornerRadius: 9))
            }
            ForEach(PracticeSurface.Shelf.allCases) { item in
                shelfItem(item)
            }
        }
    }
    @ViewBuilder private func shelfItem(_ item: PracticeSurface.Shelf) -> some View {
        let label = item.rawValue
        let frame = desk.box(label).rect(in: PracticeSurface.bounds)
        Button {
            studio.practiceAction(label)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon).font(.system(size: 13)).frame(width: 17)
                Text(label).font(.system(size: 13, weight: .medium))
                Spacer()
                if item == .archive { Text("\(desk.entries.filter(\.archived).count)").font(.system(size: 12)) }
            }.padding(.horizontal, 12).frame(width: frame.width, height: frame.height)
                .foregroundStyle(desk.shelf == item ? sea : guide)
                .background(
                    desk.shelf == item || dropTarget == label ? Color(0xDCEEEB) : .clear,
                    in: RoundedRectangle(cornerRadius: 9)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .dropDestination(for: String.self) { strings, _ in
                guard let title = strings.first else { return false }
                do {
                    try desk.dropNote(title, into: item)
                    nav.userInput(.tap(CGPoint(x: frame.midX, y: frame.midY)))
                    return true
                } catch { return false }
            } isTargeted: {
                dropTarget = $0 ? label : nil
            }
            .position(x: frame.midX, y: frame.midY)
    }
    var rows: some View {
        Group {
            HStack(spacing: 8) {
                Text(desk.shelf.rawValue).font(.system(size: 21, weight: .semibold))
                Text("\(desk.filtered.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(guide)
                Spacer()
                if desk.filtered.count > 3 {
                    Button {
                        desk.scroll(1)
                        nav.userInput(.scroll)
                    } label: {
                        Image(systemName: "chevron.up")
                    }.disabled(desk.offset == 0)
                    Button {
                        desk.scroll(-1)
                        nav.userInput(.scroll)
                    } label: {
                        Image(systemName: "chevron.down")
                    }.disabled(desk.offset + 3 >= desk.filtered.count)
                } else {
                    Text("最近更新").font(.system(size: 12)).foregroundStyle(guide)
                }
            }.frame(width: 450).position(x: 452, y: 82)
            ForEach(Array(desk.shown.enumerated()), id: \.element.id) { i, note in
                let recipe = [Color(0xD47941), Color(0x2F7DAD), Color(0x157F78)][i % 3]
                let y = 150.5 + 77 * CGFloat(i)
                Button {
                    studio.practiceAction(note.title)
                } label: {
                    HStack(spacing: 13) {
                        PalletIcon(note.icon, recipe, size: 40)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(note.title).font(.system(size: 14, weight: .semibold))
                            Text(note.body.nilIfEmpty ?? "刚刚写下的手记").font(.system(size: 12.5)).foregroundStyle(guide)
                        }.lineLimit(1)
                        Spacer()
                        if note.starred { Image(systemName: "star.fill").foregroundStyle(Color(0xF4B449)) }
                        Text(note.category).font(.system(size: 11.5)).foregroundStyle(guide)
                    }.padding(.horizontal, 15).frame(width: 450, height: 65)
                        .background(
                            desk.hovered == note.title ? Color(0xEFF9FE) : Color.white,
                            in: RoundedRectangle(cornerRadius: 11)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color(0xE1ECEC)))
                }.buttonStyle(.plain).draggable(note.title).position(x: 452, y: y)
            }
            if desk.shown.isEmpty {
                Text("这里还没有手记").foregroundStyle(guide).position(x: 452, y: 213)
            }
        }
    }
    var editor: some View {
        Group {
            hit("返回") { Label("返回", systemImage: "chevron.left").foregroundStyle(guide) }
            Text(desk.selection == nil ? "新建手记" : "编辑手记").font(.system(size: 16, weight: .semibold)).position(
                x: 360, y: 74)
            TextEditor(
                text: Binding(
                    get: { desk.draft },
                    set: { text in
                        nav.userInput(.key)
                        desk.draft = text
                    })
            ).font(.system(size: 16)).lineSpacing(6).scrollContentBackground(.hidden)
                .foregroundStyle(ink).focused($editing)
                .padding(13).frame(width: 610, height: 178).background(
                    Color(0xF5F9F8), in: RoundedRectangle(cornerRadius: 11)
                )
                .position(x: 360, y: 204)
            hit(desk.starLabel) {
                Label(desk.starLabel, systemImage: desk.selected?.starred == true ? "star.fill" : "star")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(guide)
            }
            hit("分享") { Label("分享", systemImage: "square.and.arrow.up").foregroundStyle(sea) }
            hit("保存") { block("保存", primary: true) }
        }
    }
    var share: some View {
        Group {
            Color(0x1D2D3D).opacity(0.28).contentShape(Rectangle()).onTapGesture {}
            RoundedRectangle(cornerRadius: 16).fill(paper).frame(width: 336, height: 207)
                .shadow(color: .black.opacity(0.15), radius: 15, y: 4).position(x: 366, y: 196)
            VStack(spacing: 10) {
                PalletIcon("paperplane.fill", sea, size: 38)
                Text("分享这篇手记？").font(.system(size: 18, weight: .semibold))
                Text("模拟发送，不会离开练习区。").font(.system(size: 13)).foregroundStyle(guide)
            }.position(x: 366, y: 164)
            hit("取消") { block("取消", primary: false) }
            hit("模拟发送") { block("模拟发送", primary: true) }
        }
    }
    private func block(_ name: String, primary: Bool) -> some View {
        Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(primary ? .white : ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(
                primary ? sea : Color(0xE9F1F1), in: RoundedRectangle(cornerRadius: 9))
    }
    private func hit<Label: View>(_ text: String, @ViewBuilder label: () -> Label) -> some View {
        let frame = desk.box(text).rect(in: PracticeSurface.bounds)
        return Button {
            studio.practiceAction(text)
        } label: {
            label().frame(width: frame.width, height: frame.height).contentShape(Rectangle())
        }.buttonStyle(.plain).position(x: frame.midX, y: frame.midY)
    }
}

struct Beach: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(0xC8E5FA), Color(0xBCECDD), Color(0xDFEBC1)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
            Canvas { c, s in
                for i in 0..<3 {
                    var sea = Path()
                    let n = CGFloat(i)
                    sea.move(to: .init(x: 0, y: 235 + n * 37))
                    sea.addCurve(
                        to: .init(x: 720, y: 130 + 86 * n), control1: .init(x: 300, y: 420 - n * 24),
                        control2: .init(x: 455, y: 96 + n * 120))
                    sea.addLine(to: .init(x: 720, y: 400))
                    sea.addLine(to: .init(x: 0, y: 400))
                    sea.closeSubpath()
                    c.fill(sea, with: .color(Color(0x3AA5B1).opacity(0.16 + Double(i) * 0.06)))
                }
            }
        }
    }
}
