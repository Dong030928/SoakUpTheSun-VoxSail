import SailCore
import SwiftUI

extension InkColor {
    var color: Color { Color(rgb) }
}
struct InkLayer: View {
    @ObservedObject var nav: Navigator
    let screenID: UInt32
    var compact = false
    var showPointer = true
    var diameter: Double = 20
    var avoid: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    var displayRate = 60
    @LocalState private var expiredCue: UUID?
    private var mayFade:UUID? {
        guard nav.phase != .guiding, nav.phase != .approval,
              let pointer, !pointer.pressed else { return nil }
        return pointer.id
    }
    var pins: [OverlayItem] {
        nav.ink.visible.filter { $0.monitor.id == screenID && !$0.hidden }
    }
    var pointer: PointerCue? { showPointer ? nav.pointer.flatMap { $0.monitor.id == screenID ? $0 : nil } : nil }
    private var lowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let preview = nav.provisional.filter { $0.monitor.id == screenID && !$0.hidden }
            ZStack(alignment: .topLeading) {
                InkCanvas(scene: InkScene(
                    admitted: pins, preview: preview, bounds: bounds, avoid: avoid,
                    words: nav.textRegions[screenID] ?? [], compact: compact,
                    hertz: displayRate, lowPower: lowPower, reduceMotion: reduceMotion,
                    contrast: accessibilityContrast == .increased
                )).equatable()
                if !compact && !preview.isEmpty {
                    Label("标注预览 · 接收中", systemImage: "pencil.tip")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
                        .padding(.leading, 18).padding(.top, 46)
                }
                if let cue = nav.speechTarget, cue.monitor.id == screenID {
                    Circle().strokeBorder(Color(0x147C77), style: StrokeStyle(lineWidth: 2.6, dash: [5, 3]))
                        .frame(width: 46, height: 46).shadow(color: .white.opacity(0.9), radius: 2)
                        .position(cue.position.inRect(bounds))
                        .accessibilityLabel("语音指令预览")
                }
                if let pointer, expiredCue != pointer.id || mayFade == nil {
                    if case .drag(_, let end) = nav.checkpoint?.item.action {
                        Path { path in
                            path.move(to: pointer.position.inRect(bounds))
                            path.addLine(to: end.inRect(bounds))
                        }.stroke(Color(0x4266EB), style: StrokeStyle(lineWidth: 2.4, dash: [6, 6]))
                        Circle().strokeBorder(Color(0x4266EB), style: StrokeStyle(lineWidth: 2.5, dash: [5, 4]))
                            .frame(width: 42, height: 42).position(end.inRect(bounds))
                    }
                    let dot = CueDot(pressed: pointer.pressed, teach: nav.phase == .guiding)
                        .scaleEffect(diameter / 24.0)
                    if let flight = pointer.flight, !reduceMotion {
                        let ms = flight.remaining(at: ProcessInfo.processInfo.systemUptime)
                        let cadence = InkCadence(hertz: displayRate, animatedStrokes: 1, compact: compact, lowPower: lowPower)
                        let count = Int(ceil(Double(ms) / (1000 * cadence.interval)))
                        let start = Date()
                        let frames = (0...count).map { start + Double($0) * cadence.interval }
                        TimelineView(.explicit(frames)) { _ in
                            dot.position(flight.position(at: ProcessInfo.processInfo.systemUptime).inRect(bounds))
                        }.id(pointer.id)
                    } else {
                        dot.position(pointer.position.inRect(bounds))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: pointer.position)
                    }
                }
            }.frame(width: bounds.width, height: bounds.height)
        }.task(id:mayFade) {
            expiredCue = nil
            guard let cue = mayFade else { return }
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            guard !Task.isCancelled, cue == mayFade else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.16)) { expiredCue = cue }
        }.allowsHitTesting(false)
    }
}

private struct InkScene: Equatable {
    let admitted: [OverlayItem]
    let preview: [OverlayItem]
    let bounds: CGRect
    let avoid: CGRect?
    let words: [Patch]
    let compact: Bool
    let hertz: Int
    let lowPower: Bool
    let reduceMotion: Bool
    let contrast: Bool
}

/// Keep the canvas independent of pointer motion, microphone level and other
/// Navigator notifications. Its clock stops on the exact last frame.
private struct InkCanvas: View, Equatable {
    let scene: InkScene
    @LocalState private var layout = InkLayoutCache()
    @LocalState private var drawnThrough: Date?
    private struct Playback: Hashable {
        let end: Date?
        let reduceMotion: Bool
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.scene == rhs.scene }

    var body: some View {
        let visible = scene.admitted
        let all = visible + scene.preview
        let drawings = layout.layout(all, bounds: scene.bounds, words: scene.words,
                                     avoid: scene.avoid, compact: scene.compact, admittedCount: visible.count)
        let end = visible.map { $0.animationEnd(stagger: $0.drawingDelay) }.max()
        let now = Date()
        let complete = scene.reduceMotion || drawnThrough == end || (end ?? .distantPast) <= now
        let active = visible.filter { $0.strokeTime > 0 && $0.born + $0.drawingDelay + $0.strokeTime > now }
        let pace = InkCadence(hertz: scene.hertz, animatedStrokes: active.count,
                              compact: scene.compact, lowPower: scene.lowPower)
        TimelineView(.animation(minimumInterval: pace.interval, paused: complete)) { time in
            Canvas { context, _ in
                context.withCGContext { g in
                    for i in all.indices {
                        let item = all[i]
                        let preview = i >= visible.count
                        let settled = preview || complete
                        let age = time.date.timeIntervalSince(item.born) - item.drawingDelay
                        let amount = settled ? 1 : item.strokeFraction(age: age)
                        let caption = settled ? item.pin.caption : item.caption(at: time.date)
                        drawings[i].paint(item.pin, in: g, amount: amount, caption: caption,
                                          onScreen: true, contrast: scene.contrast, opacity: preview ? 0.56 : 1)
                    }
                }
            }
        }
        .task(id: Playback(end: end, reduceMotion: scene.reduceMotion)) {
            // Once the user has seen the final state, disabling Reduce
            // Motion mid-sweep must not run that same animation again.
            guard let end, drawnThrough != end else { return }
            if scene.reduceMotion { drawnThrough = end; return }
            let remaining = end.timeIntervalSinceNow
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            if !Task.isCancelled { drawnThrough = end }
        }
    }
}

struct CueDot: View {
    var pressed: Bool
    var teach: Bool
    @LocalState private var pulse = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var color: Color { Color(teach ? 0x009E85 : 0x315CF6) }
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.1)).frame(width: 54, height: 54)
            Circle().strokeBorder(.white.opacity(0.95), lineWidth: 4.7).frame(width: 39, height: 39)
            Circle().strokeBorder(color, lineWidth: 2.7).frame(width: 37, height: 37)
            Circle().fill(color).frame(width: pressed ? 17 : 10, height: pressed ? 17 : 10)
                .overlay(Circle().stroke(.white, lineWidth: 1.8))
            Circle().strokeBorder(color, lineWidth: 2).frame(width: 38, height: 38)
                .scaleEffect(pulse ? 1.7 : 1).opacity(pulse ? 0 : 0.75)
                .animation(reduce ? nil : .easeOut(duration: 1.28).repeatForever(autoreverses: false), value: pulse)
        }.scaleEffect(pressed ? 0.76 : 1)
            .shadow(color: color.opacity(0.17), radius: 6, y: 2)
            .onAppear { pulse = true }
    }
}
