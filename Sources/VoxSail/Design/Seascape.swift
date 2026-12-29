import SailCore
import SwiftUI

/// Vector artwork is shared by the app icon and the in-window mark.
struct SailMark: View {
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 100, y: size.height / 100)
            let pad = Path(
                roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerSize: CGSize(width: 24, height: 24),
                style: .continuous)
            c.clip(to: pad)
            c.fill(
                pad,
                with: .linearGradient(
                    Gradient(colors: [Color(0x29CCDC), Color(0x3581F1), Color(0x2542CC)]),
                    startPoint: .init(x: 17, y: -3), endPoint: .init(x: 72, y: 96)))
            var tide = Path()
            tide.move(to: .init(x: -10, y: 84))
            tide.addCurve(to: .init(x: 117, y: 47), control1: .init(x: 18, y: 40), control2: .init(x: 74, y: 97))
            tide.addLine(to: .init(x: 120, y: 110))
            tide.addLine(to: .init(x: -10, y: 110))
            tide.closeSubpath()
            c.fill(tide, with: .color(Color(0x162990).opacity(0.3)))
            var white = Path()
            white.move(to: .init(x: 59, y: 14))
            white.addQuadCurve(to: .init(x: 82, y: 59), control: .init(x: 60, y: 41))
            white.addQuadCurve(to: .init(x: 46, y: 61), control: .init(x: 67, y: 56))
            white.addQuadCurve(to: .init(x: 59, y: 14), control: .init(x: 55, y: 41))
            c.fill(white, with: .color(.white))
            var wake = Path()
            wake.move(to: .init(x: 16, y: 70))
            wake.addCurve(to: .init(x: 85, y: 64), control1: .init(x: 41, y: 78), control2: .init(x: 65, y: 59))
            wake.addCurve(to: .init(x: 16, y: 70), control1: .init(x: 66, y: 80), control2: .init(x: 34, y: 90))
            c.fill(wake, with: .color(.white))
            for (i, h) in [9.0, 20, 33, 45].enumerated() {
                let x = Double(i) * 8.1 + 18
                var bar = Path()
                bar.move(to: .init(x: x, y: 61 - h))
                bar.addLine(to: .init(x: x - 4, y: 61))
                c.stroke(
                    bar, with: .color(Color(0xD1FFFF).opacity(0.76 + Double(i) * 0.077)),
                    style: StrokeStyle(lineWidth: 4.8, lineCap: .round))
            }
            c.stroke(pad, with: .color(.white.opacity(0.17)), lineWidth: 1.8)
        }.aspectRatio(1, contentMode: .fit)
    }
}

struct Voyage: View {
    var sunset = false
    var body: some View {
        Canvas { context, size in
            let sc = min(size.width / 400, size.height / 175)
            context.translateBy(x: (size.width - 400 * sc) / 2, y: (size.height - 175 * sc) / 2)
            context.scaleBy(x: sc, y: sc)
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
            func gradient(_ a: Color, _ b: Color, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double)
                -> GraphicsContext.Shading
            {
                .linearGradient(Gradient(colors: [a, b]), startPoint: p(x1, y1), endPoint: p(x2, y2))
            }
            let deep = Color(sunset ? 0x4868A9 : 0x204BC1)
            let accent = Color(sunset ? 0xF07D52 : SailRGB.sky)
            let sea = Color(sunset ? 0xFFB46C : 0x27BFC9)
            let glow = Color(sunset ? 0xFEA455 : 0x7DDDE2)
            let disc = Path(ellipseIn: CGRect(x: 226, y: 9, width: 119, height: 119))
            context.fill(disc, with: gradient(glow.opacity(0.40), glow.opacity(0.015), 233, 4, 262, 129))
            for i in 0..<3 {
                let inset = Double(i) * 9
                let arc = Path(
                    ellipseIn: CGRect(x: 212 - inset, y: -5 - inset, width: 147 + 2 * inset, height: 147 + 2 * inset))
                context.stroke(arc, with: .color(glow.opacity(0.18)), lineWidth: 0.65)
            }
            var sun = Path(ellipseIn: CGRect(x: 303, y: 42, width: 27, height: 27))
            context.fill(sun, with: gradient(Color(0xFFCA72), Color(0xFF9470), 307, 41, 328, 70))
            for (x, y, w) in [(130.0, 37.0, 31.0), (149, 28, 16), (349, 79, 19)] {
                var bird = Path()
                bird.move(to: p(x, y))
                bird.addQuadCurve(to: p(x + w * 0.46, y + 4), control: p(x + w * 0.29, y - 3))
                bird.addQuadCurve(to: p(x + w, y - 3), control: p(x + w * 0.66, y - 4))
                context.stroke(
                    bird, with: .color(deep.opacity(0.54)), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
            }
            for i in 0..<4 {
                let h = Double(i)
                var line = Path()
                line.move(to: p(7, 100 + h * 8))
                line.addCurve(to: p(399, 125 - h * 7), control1: p(149, 186 - h * 9), control2: p(238, 60 + h * 25))
                context.stroke(
                    line, with: gradient(sea.opacity(0), accent.opacity(0.22), 12, 130, 286, 111), lineWidth: 0.87)
            }
            for i in 0..<32 {
                let x = 26 + Double(i) * 5.7
                let y = 87 + 7 * sin(Double(i) / 3.5)
                let gain = 2 + abs(sin(Double(i) * 0.82)) * 11 + 13 * abs(sin(Double(i) * 0.27))
                var l = Path()
                let amp = gain * pow(sin(Double(i) * Double.pi / 32), 1.5)
                l.move(to: p(x, y - amp))
                l.addLine(to: p(x, y + amp))
                context.stroke(
                    l, with: gradient(sea.opacity(0.2), accent.opacity(0.92), 19, 124, 200, 60),
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
            for i in 0..<3 {
                let d = Double(i) * 8
                var wave = Path()
                wave.move(to: p(34 + d * 2, 131 + d * 0.5))
                wave.addCurve(
                    to: p(396 - d * 3, 104 + d * 1.8), control1: p(160 + d, 172 + d * 2), control2: p(282, 103 + d))
                wave.addCurve(to: p(34 + d * 2, 131 + d * 0.5), control1: p(300, 114 + d), control2: p(170, 212 - d))
                context.fill(
                    wave,
                    with: gradient(
                        (i == 1 ? accent : sea).opacity(0.08), (i == 1 ? accent : sea).opacity(0.6), 33, 132, 350, 124))
            }
            var mast = Path()
            mast.move(to: p(259, 18))
            mast.addLine(to: p(246, 126))
            context.stroke(mast, with: .color(deep), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            var sail = Path()
            sail.move(to: p(264, 26))
            sail.addQuadCurve(to: p(303, 108), control: p(267, 72))
            sail.addQuadCurve(to: p(251, 116), control: p(275, 105))
            sail.closeSubpath()
            context.fill(sail, with: gradient(.white, Color(0xBFE4FD), 269, 46, 286, 122))
            context.stroke(sail, with: .color(deep.opacity(0.24)), lineWidth: 0.85)
            var main = Path()
            main.move(to: p(253, 32))
            main.addQuadCurve(to: p(184, 112), control: p(228, 83))
            main.addQuadCurve(to: p(242, 116), control: p(209, 105))
            main.addQuadCurve(to: p(253, 32), control: p(240, 74))
            context.fill(main, with: gradient(accent, deep, 212, 37, 253, 113))
            var stripe = Path()
            stripe.move(to: p(253, 32))
            stripe.addQuadCurve(to: p(184, 112), control: p(228, 83))
            stripe.addQuadCurve(to: p(204, 110), control: p(190, 110))
            stripe.addQuadCurve(to: p(253, 32), control: p(233, 83))
            context.fill(stripe, with: .color(.white.opacity(0.31)))
            var hull = Path()
            hull.move(to: p(177, 120))
            hull.addQuadCurve(to: p(316, 112), control: p(246, 129))
            hull.addQuadCurve(to: p(279, 135), control: p(305, 131))
            hull.addLine(to: p(195, 135))
            hull.closeSubpath()
            context.fill(hull, with: gradient(deep, Color(0x153582), 189, 123, 304, 119))
            sun = Path()
            sun.move(to: p(259, 19))
            sun.addLine(to: p(231, 23))
            sun.addLine(to: p(257, 29))
            sun.closeSubpath()
            context.fill(sun, with: .color(Color(0xFF945F)))
            for (x, y, w) in [(122.0, 123.0, 41.0), (169, 141, 26), (265, 146, 52), (352, 112, 26), (210, 151, 30)] {
                var streak = Path()
                streak.move(to: p(x, y))
                streak.addLine(to: p(x + w, y - 1))
                context.stroke(
                    streak, with: .color(accent.opacity(0.55)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
        }.accessibilityHidden(true)
    }
}

struct IconArt: View {
    var body: some View {
        GeometryReader { geo in
            SailMark().frame(width: geo.size.width * 0.81, height: geo.size.width * 0.81)
                .shadow(color: Color(0x121F48).opacity(0.32), radius: geo.size.width * 0.026, y: geo.size.width * 0.021)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
