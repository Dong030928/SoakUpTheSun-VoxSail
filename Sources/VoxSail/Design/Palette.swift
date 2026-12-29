import MacBridge
import SailCore
import SwiftUI

// Refer to the stable property wrapper explicitly. Some CLT-only SDKs expose a
// same-name macro but do not ship the SwiftUI macro plug-in.
typealias LocalState<Value> = SwiftUI.State<Value>

extension Color {
    init(_ rgb: UInt32) {
        self.init(
            .sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
            blue: Double(rgb & 255) / 255)
    }
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { view in
                let rgb = view.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
                    blue: Double(rgb & 255) / 255, alpha: 1)
            })
    }
    private static let shellLight: UInt32 = 0xF8FAFD
    private static let paperDark: UInt32 = 0x252B37
    private static func readingInk(_ light: UInt32, _ dark: UInt32) -> Color {
        adaptive(InkContrast.readable(light, on: shellLight), InkContrast.readable(dark, on: paperDark))
    }
    static let shell = adaptive(shellLight, SailRGB.deep)
    static let rail = adaptive(0xEFF3F9, 0x202430)
    static let paper = adaptive(0xFFFFFF, paperDark)
    static let tray = adaptive(0xF3F6FB, 0x2D3443)
    static let outline = adaptive(0xDEE5F0, 0x373F52)
    static let dividerInk = adaptive(0xE9EDF5, 0x353B4A)
    static let heading = adaptive(0x192842, 0xF3F6FE)
    static let bodyInk = adaptive(0x44556E, 0xC6D1E2)
    static let subtle = readingInk(0x697991, SailRGB.mist)
    static let tide = readingInk(0x335FDB, 0x89A8FF)
    static let primaryButton = adaptive(SailRGB.tide, 0x3D68E9)
    static let paleTide = adaptive(0xE1EBFF, 0x273D62)
    static let lagoon = readingInk(SailRGB.lagoon, 0x5FD6BC)
    static let paleGreen = adaptive(0xE0F6EF, 0x193C3C)
    static let sunset = readingInk(SailRGB.amber, SailRGB.sunset)
    static let danger = readingInk(SailRGB.rose, 0xFF8593)
}
extension View {
    func card(corner: CGFloat = 16, fill: Color = .paper, line: Color = .outline, shadow: Bool = false) -> some View {
        self.background(
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(fill)
                .shadow(color: Color(0x243858).opacity(shadow ? 0.054 : 0), radius: 12, x: 0, y: 5)
        )
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(line, lineWidth: 0.85))
    }
    func inputShell(padding: CGFloat = 10) -> some View {
        self.textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, padding)
            .card(corner: 9, fill: .shell)
    }
    func handCursor() -> some View {
        onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
    func guideText(_ size: CGFloat = 13) -> some View {
        font(.system(size: size)).foregroundStyle(Color.subtle).lineSpacing(3).fixedSize(
            horizontal: false, vertical: true)
    }
    func rowTitle() -> some View { font(.system(size: 14, weight: .medium)).foregroundStyle(Color.heading) }
    func dashboardBody() -> some View {
        frame(maxWidth: 870, alignment: .leading).padding(.horizontal, 38).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}
struct PressStyle: ButtonStyle {
    enum Paint { case strong, quiet, tinted, outline, stop, flat }
    var paint: Paint
    var compact: Bool
    init(_ paint: Paint = .strong, compact: Bool = false) {
        self.paint = paint
        self.compact = compact
    }
    @Environment(\.isEnabled) var enabled
    var foreground: Color {
        switch paint {
        case .strong: return .white
        case .stop: return .danger
        case .flat, .tinted: return .tide
        default: return .bodyInk
        }
    }
    var back: Color {
        switch paint {
        case .strong: return .primaryButton
        case .stop: return .danger.opacity(0.09)
        case .tinted: return .paleTide
        case .quiet: return .tray
        case .flat: return .clear
        case .outline: return .paper
        }
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: compact ? 12.5 : 13.5, weight: .medium)).lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, paint == .flat ? 0 : (compact ? 11 : 16))
            .frame(height: compact ? 30 : 37)
            .background(back, in: RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .strokeBorder(paint == .outline ? Color.outline : .clear)
            )
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.46 : (configuration.isPressed ? 0.69 : 1))
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
    }
}
struct PalletIcon: View {
    let symbol: String
    var color: Color = .tide
    var size: CGFloat = 34
    init(_ symbol: String, _ color: Color = .tide, size: CGFloat = 34) {
        self.symbol = symbol
        self.color = color
        self.size = size
    }
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(color).frame(width: size, height: size)
            .background(color.opacity(0.105), in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
    }
}
struct CircleButton: View {
    let symbol: String
    let title: String
    var color: Color = .bodyInk
    var size: CGFloat = 30
    let action: () -> Void
    @LocalState private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(color).frame(width: size, height: size)
                .background(color.opacity(hover ? 0.12 : 0.045), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title).onHover { hover = $0 }
    }
}
struct KeyCap: View {
    let value: String
    init(_ value: String) { self.value = value }
    var body: some View {
        Text(value).font(.system(size: 12.5, weight: .medium, design: .rounded)).foregroundStyle(Color.bodyInk)
            .fixedSize().padding(.horizontal, 7).padding(.vertical, 3)
            .card(corner: 6, fill: .paper, line: .outline)
            .shadow(color: Color.heading.opacity(0.06), radius: 0, y: 1)
    }
}
struct Flag: View {
    var text: String
    var color: Color = .lagoon
    var icon: String?
    init(_ value: String, _ color: Color = .lagoon, icon: String? = nil) {
        self.text = value
        self.color = color
        self.icon = icon
    }
    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon).font(.system(size: 11, weight: .medium))
            } else {
                Circle().frame(width: 6, height: 6)
            }
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }.foregroundStyle(color).padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.09), in: Capsule())
    }
}
struct PageTitle<Extra: View>: View {
    let name: String
    let help: String?
    @ViewBuilder var extra: Extra
    init(_ name: String, _ help: String? = nil, @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.name = name
        self.help = help
        self.extra = extra()
    }
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(name).font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.heading)
                if let help { Text(help).guideText() }
            }
            Spacer(minLength: 6)
            extra
        }.padding(.top, 7)
    }
}
struct Subhead<Extra: View>: View {
    let text: String
    @ViewBuilder var extra: Extra
    init(_ text: String, @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.text = text
        self.extra = extra()
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.heading)
            Spacer()
            extra
        }
    }
}
struct NoteLine: View {
    var text: String
    var warning: Bool
    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle").font(.system(size: 12))
            Text(text).font(.system(size: 12.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(warning ? Color.sunset : Color.subtle)
    }
}
extension TravelPhase {
    var tint: Color {
        switch self {
        case .finished, .ready: return .lagoon
        case .failed: return .danger
        case .paused, .approval, .question: return .sunset
        case .stopped: return .subtle
        default: return .tide
        }
    }
    var symbol: String {
        switch self {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .stopped: return "stop.circle"
        case .approval: return "hand.raised.fill"
        case .paused: return "pause.circle.fill"
        case .guiding: return "hand.tap.fill"
        case .question: return "questionmark.bubble.fill"
        case .performing: return "cursorarrow.click"
        case .reading, .verifying: return "viewfinder"
        default: return "waveform"
        }
    }
}
struct VoicePulse: View {
    var level: Double
    var active: Bool
    var color: Color = .tide
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !active)) { context in
            let tick = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<18, id: \.self) { index in
                    let wave = abs(sin(Double(index) * 1.96 + tick * 8.2))
                    let amp = active ? 3 + (5 + level * 22) * wave : 2.5
                    Capsule().fill(color.opacity(0.7 + wave * 0.25)).frame(width: 3, height: amp)
                }
            }.frame(height: 30)
        }.accessibilityHidden(true)
    }
}
