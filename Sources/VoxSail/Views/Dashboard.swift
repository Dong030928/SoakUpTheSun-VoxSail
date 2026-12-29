import MacBridge
import SailCore
import SwiftUI

struct Dashboard: View {
    @ObservedObject var studio: Studio
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(studio: studio).frame(width: 206)
            Rectangle().fill(Color.outline).frame(width: 0.75)
            ZStack(alignment: .top) {
                Color.shell
                Group {
                    switch studio.destination {
                    case .home, .live: LiveView(studio: studio, call: studio.call, meter: studio.hub.meter)
                    case .practice:
                        if studio.relayVisible {
                            RelayPage(studio: studio, lesson: studio.relay, voice: studio.voice)
                        } else {
                            PracticePage(studio: studio, nav: studio.training, notebook: studio.notebook)
                        }
                    case .journal: Journal(studio: studio)
                    case .access: AccessView(studio: studio, book: studio.access)
                    case .voice: VoiceSettings(studio: studio, voice: studio.voice)
                    case .model:
                        ServiceSettings(
                            studio: studio, hub: studio.hub, meter: studio.hub.meter, accounts: studio.hub.accounts)
                    }
                }.padding(.top, 33)
            }
        }.background(Color.shell).tint(Color.tide)
            .font(.system(size: 13))
            .foregroundStyle(Color.heading)
            .ignoresSafeArea()
    }
}

struct Sidebar: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                SailMark().frame(width: 42, height: 42).shadow(color: Color.tide.opacity(0.18), radius: 5, y: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text("声帆").font(.system(size: 20, weight: .semibold))
                    Text("VoxSail").font(.system(size: 12.5, weight: .medium, design: .rounded)).foregroundStyle(
                        Color.subtle)
                }
            }.padding(.leading, 10).padding(.top, 51)
            group("工作区", [.live, .journal])
            group("设置", [.voice, .model, .access])
            Spacer(minLength: 15)
            if studio.voice.live {
                Button {
                    studio.voice.cancel()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "mic.fill").foregroundStyle(Color.danger)
                        Text(studio.voice.isRemote ? "在线语音开启中" : "麦克风开启中").font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 0)
                        Image(systemName: "stop.circle.fill").font(.system(size: 15)).foregroundStyle(Color.danger)
                    }.padding(10).background(Color.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).padding(.bottom, 9).help("结束当前语音").accessibilityLabel("关闭麦克风")
            }
            if studio.nav.phase.active {
                Button {
                    studio.open(.live)
                } label: {
                    HStack(spacing: 8) {
                        Flag(studio.nav.phaseTitle, studio.nav.phase.tint)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.subtle)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 10).padding(.bottom, 14)
            }
            Button {
                studio.open(.voice)
            } label: {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Image(systemName: "command").font(.system(size: 12, weight: .medium))
                        Text("全局快捷键").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }.foregroundStyle(Color.subtle)
                    if !studio.preferences.enabledKeys || !studio.conflicts.isEmpty {
                        Text(!studio.preferences.enabledKeys ? "全局快捷键已关闭" : "有快捷键被占用，点此更换")
                            .font(.system(size: 12)).foregroundStyle(Color.sunset).fixedSize(
                                horizontal: false, vertical: true)
                    } else {
                        keyHint("按住说话", .talk)
                        keyHint("立即停止", .stop)
                    }
                }.padding(.horizontal, 13).padding(.vertical, 14)
                    .card(corner: 13, fill: Color.paper.opacity(0.65), line: Color.outline)
            }.buttonStyle(.plain).padding(.horizontal, 2).padding(.bottom, 20)
        }.padding(.horizontal, 14)
            .frame(maxHeight: .infinity, alignment: .topLeading).background(Color.rail)
    }
    private func group(_ title: String, _ items: [Destination]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                .padding(.horizontal, 12).padding(.bottom, 6)
            ForEach(items) { page in SideItem(page: page, selected: studio.destination == page) { studio.open(page) } }
        }.padding(.top, 29)
    }
    private func keyHint(_ label: String, _ purpose: ShortcutPurpose) -> some View {
        HStack(spacing: 5) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Color.bodyInk)
            Spacer(minLength: 0)
            KeyCap(studio.key(purpose))
        }
    }
}

struct SideItem: View {
    var page: Destination
    var selected: Bool
    let action: () -> Void
    @LocalState private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: page.icon).font(.system(size: 15, weight: selected ? .semibold : .regular)).frame(
                    width: 20)
                Text(page.title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                Spacer()
            }.foregroundStyle(selected ? Color.tide : .bodyInk)
                .padding(.horizontal, 13)
                .frame(height: 39)
                .background(
                    selected ? Color.paleTide : hovered ? Color.heading.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
struct ModeControl: View {
    @Binding var choice: DriveMode
    var small = false
    var body: some View {
        HStack(spacing: 2) {
            ForEach(DriveMode.allCases) { option in
                let selected = option == choice
                Button {
                    choice = option
                } label: {
                    HStack(spacing: 6) {
                        if !small { Image(systemName: option.symbol).font(.system(size: 12.5, weight: .medium)) }
                        Text(option.title).font(.system(size: small ? 12 : 13, weight: selected ? .medium : .regular))
                    }.lineLimit(1).foregroundStyle(selected ? Color.tide : Color.bodyInk)
                        .padding(.horizontal, small ? 10 : 11).frame(height: small ? 25 : 30)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.paper)
                                    .shadow(color: Color(0x2B4F80).opacity(0.09), radius: 3, y: 1)
                            }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(option.hint).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(Color.tray, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
