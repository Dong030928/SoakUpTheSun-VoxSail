import CoreGraphics
import CoreText
import Foundation
import SailCore

/// An independent measurement of printed Han characters in a uniform,
/// single-line editor. No prompt, OCR text or intended character is provided.
/// Only compact features of the installed system font are kept in memory.
enum HanInk {
    struct Match: Sendable {
        let text: String
        let bounds: CGRect
        let error: Double
        let separation: Double
        let runner: Double
        /// Largest per-letter cost / alternate cost. Mixing the worst
        /// score of one letter with the runner-up for a different letter
        /// could reject a line even though each glyph passed separately.
        let ratio: Double
        var background: Int = 255
        var clear: Bool { error <= 0.085 && separation >= 0.048 && ratio * 1.6 < 1 }
    }
    private struct InkBox {
        var x0, x1, y0, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var dimension: Int { max(width, height) }
        var rect: CGRect { CGRect(x: x0, y: y0, width: width, height: height) }
    }
    private struct Shape: Sendable {
        var feature: [UInt8]
        var span: Int
        var total: Int
        var ratio: Double
        func difference(_ v: Shape) -> Double {
            let change = abs(log(ratio / v.ratio))
            guard change < 0.42, feature.count == v.feature.count else { return 1 }
            var difference = 0
            for i in feature.indices { difference += abs(Int(feature[i]) - Int(v.feature[i])) }
            return cost(difference, with: v, change: change)
        }

        // Similar symbols may differ only by a short hook. Compare local
        // ink as well as overall error. This expensive check is limited to
        // ambiguous, well-resolved glyphs and never changes the winner.
        func detailCost(_ v: Shape) -> Double {
            let direct = difference(v)
            guard direct < 0.2, feature.count == 1024 else { return direct }
            var regions = [Int](repeating: 0, count: 16)
            for i in feature.indices {
                regions[(i / 256) * 4 + (i % 32) / 8] += Int(feature[i]) - Int(v.feature[i])
            }
            let peak = Double(regions.map { abs($0) }.max() ?? 0) / (8 * 8 * 255)
            return direct + peak * 0.12 + abs(log(ratio / v.ratio)) * 0.13
        }

        func cost(_ difference: Int, with v: Shape, change: Double) -> Double {
            guard change < 0.42 else { return 1 }
            return Double(difference) / Double(max(1, total + v.total)) + 0.13 * change
        }
    }
    private static func gray(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue)
    }
    private struct Plane {
        let w, h: Int
        let data: UnsafePointer<UInt8>
        let background: Int
        let bright: Bool
        let contrast: Int
        init?(_ ctx: CGContext, background: Int = 255) {
            w = ctx.width
            h = ctx.height
            guard let raw = ctx.data?.assumingMemoryBound(to: UInt8.self), w == ctx.bytesPerRow else { return nil }
            data = UnsafePointer(raw)
            self.background = background
            bright = background > 144
            contrast = bright ? background : 255 - background
        }
        func weight(_ p: Int) -> Int {
            max(0, bright ? background - Int(data[p]) : Int(data[p]) - background)
        }
        func box(_ a: Int, _ b: Int) -> InkBox? {
            guard a >= 0, b <= w, a < b else { return nil }
            var box = InkBox(x0: b, x1: a, y0: h, y1: 0)
            let cutoff = max(36, contrast / 4)
            var count = 0
            for y in 0..<h {
                let base = y * w
                for x in a..<b where weight(base + x) > cutoff {
                    count += 1
                    box.x0 = min(x, box.x0)
                    box.x1 = max(x + 1, box.x1)
                    box.y0 = min(y, box.y0)
                    box.y1 = max(y + 1, box.y1)
                }
            }
            guard count >= 20, box.width > 0, box.height > 0, box.dimension >= 13, box.height <= 128 else {
                return nil
            }
            return box
        }

        // Integrate exactly the portion of each pixel falling inside each
        // grid square. This avoids a discontinuity at fractional pixel sizes.
        func shape(_ box: InkBox, side: Int) -> Shape? {
            let width = box.width
            let height = box.height
            var samples = [Int](repeating: 0, count: side * side)
            for y in 0..<height {
                let pixel = (y + box.y0) * w + box.x0
                let v0 = y * side
                let v1 = v0 + side
                for x in 0..<width {
                    let amount = weight(pixel + x)
                    if amount < 20 { continue }
                    let u0 = x * side
                    let u1 = u0 + side
                    for row in v0 / height...(v1 - 1) / height {
                        let yy = min(v1, (row + 1) * height) - max(v0, row * height)
                        for col in u0 / width...(u1 - 1) / width {
                            let xx = min(u1, (col + 1) * width) - max(u0, col * width)
                            samples[row * side + col] += xx * yy * amount
                        }
                    }
                }
            }
            let norm = max(1, width * height * contrast)
            let grid = samples.map { UInt8(min(255, ($0 * 255 + norm / 2) / norm)) }
            let total = grid.reduce(0) { $0 + Int($1) }
            guard total >= side * side * 10 else { return nil }
            return Shape(feature: grid, span: box.dimension, total: total, ratio: Double(width) / Double(height))
        }

        /// Split only through blank columns. Reject decorations, multiple
        /// lines, edges cut off by a scroll, or touching glyphs.
        func tiles(count: Int) -> [InkBox]? {
            guard (1...32).contains(count), let line = box(0, w), line.x0 > 1, line.y0 > 1, line.x1 + 1 < w,
                line.y1 + 1 < h
            else { return nil }
            let pitch = Double(line.width) / Double(count)
            guard pitch >= 12, pitch <= 128, Double(line.height) < pitch * 1.75 else { return nil }
            var previous = line.x0
            var boxes = [InkBox]()
            for n in 1...count {
                var end = line.x1
                if n < count {
                    let x = line.x0 + Int((pitch * Double(n)).rounded())
                    var split: Int?
                    for d in 0...max(1, Int(pitch * 0.19)) {
                        for c in [x + d, x - d] where c > previous && c < line.x1 {
                            if (line.y0..<line.y1).allSatisfy({ weight($0 * w + c) < 40 }) {
                                split = c
                                break
                            }
                        }
                        if split != nil { break }
                    }
                    guard let split else { return nil }
                    end = split
                }
                guard let symbol = box(previous, end),
                    symbol.dimension <= 128, Double(symbol.dimension) >= pitch * 0.61,
                    Double(symbol.dimension) < pitch * 1.62,
                    symbol.width >= max(4, Int(pitch * 0.27)),
                    // A dash and a single horizontal Han stroke can be
                    // visually indistinguishable in an isolated field.
                    count > 2 || min(symbol.height, symbol.width) * 4 >= symbol.dimension
                else { return nil }
                boxes.append(symbol)
                previous = end
            }
            return boxes
        }
    }
    private struct Entry: Sendable {
        let scalar: UInt16
        let shape: Shape
    }
    private static let coarse = 14
    private static let fine = 32
    private static let face = "PingFangSC-Regular" as CFString
    private static func printed(_ glyph: CGGlyph, font: CTFont, context: CGContext, side: Int) -> Shape? {
        let edge = context.width
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
        context.setFillColor(gray: 0, alpha: 1)
        var g = glyph
        var p = CGPoint(x: edge / 8, y: edge / 4)
        CTFontDrawGlyphs(font, &g, &p, 1, context)
        return withExtendedLifetime(context) {
            guard let sample = Plane(context), let ink = sample.box(0, edge) else { return nil }
            return sample.shape(ink, side: side)
        }
    }
    #if VOX_GLYPH_STUDY
        static var engineEnabled = false
        static func prepare() -> [Int] { [flat.count, flatBrush.count] }
    #else
        private static var engineEnabled: Bool { FeatureRows.available }
    #endif
    // Font-only work. This cannot read a screen or a draft. It shares
    // the standard lazy index with the verifier and never primes the optional face.
    private static let preparation = Task.detached(priority: .utility) { () -> Int in
        let started = ProcessInfo.processInfo.systemUptime
        guard !library.isEmpty else { return -1 }
        if engineEnabled { _ = flat.count }
        return Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
    static func prepareRegular() -> Task<Int, Never> { preparation }

    private static let library = index(face)
    // Packing is lazy and skipped on Swift-only builds. Index order is unchanged.
    private static let flat = library.flatMap { $0.shape.feature }
    private static let flatBrush = brush.flatMap { $0.shape.feature }
    // This index stays lazy. Opening the normal editor does not build it.
    private static let brush = index("STKaitiSC-Regular" as CFString)
    private static func index(_ primary: CFString) -> [Entry] {
        guard let ctx = gray(72, 72) else { return [] }
        let font = CTFontCreateWithName(primary, 48, nil)
        guard CTFontCopyPostScriptName(font) as String == primary as String else { return [] }
        var features = [Entry]()
        features.reserveCapacity(21000)
        for code in UInt16(0x4e00)...UInt16(0x9fff) {
            var value = code
            var glyph = CGGlyph(0)
            guard CTFontGetGlyphsForCharacters(font, &value, &glyph, 1), glyph != 0,
                let shape = printed(glyph, font: font, context: ctx, side: coarse)
            else { continue }
            features.append(Entry(scalar: code, shape: shape))
        }
        return features
    }
    private static let styles = [
        face, "PingFangSC-Medium" as CFString, "HiraginoSansGB-W3" as CFString,
        "STKaitiSC-Regular" as CFString,
    ]

    private static func cost(_ symbol: UInt16, font base: CTFont, against observed: Shape, span: Double? = nil, detailed: Bool = false) -> Double {
        var value = symbol
        var glyph = CGGlyph(0)
        guard CTFontGetGlyphsForCharacters(base, &value, &glyph, 1), glyph != 0 else { return 1 }
        let dimension: Double
        if let span { dimension = span }
        else {
            let rect = CTFontGetBoundingRectsForGlyphs(base, .horizontal, &glyph, nil, 1)
            dimension = max(rect.width, rect.height)
        }
        guard (8...65).contains(dimension) else { return 1 }
        let size = Int((48 * Double(observed.span) / dimension).rounded())
        guard (14...112).contains(size) else { return 1 }
        var distance = 1.0
        let radius = detailed ? 3 : 2
        for at in (size - radius)...(size + radius) {
            let font = CTFontCreateCopyWithAttributes(base, CGFloat(at), nil, nil)
            guard let ctx = gray(at * 2, at * 2),
                let shape = printed(glyph, font: font, context: ctx, side: fine)
            else { continue }
            distance = min(distance, detailed ? observed.detailCost(shape) : observed.difference(shape))
        }
        return distance
    }
    private static func best(_ coarseInk: Shape, _ detailed: Shape) throws -> (String, Double, Double)? {
        let standard = try rank(coarseInk, detailed, entries: library, packed: flat, faces: styles)
        if let standard, standard.1 <= 0.085 { return standard }
        try Task.checkCancellation()
        guard let alternate = try rank(coarseInk, detailed, entries: brush, packed: flatBrush, faces: ["STKaitiSC-Regular" as CFString])
        else { return standard }
        guard let standard else { return alternate }
        let (first, second) = standard.1 < alternate.1 ? (standard, alternate) : (alternate, standard)
        // A different face of the same glyph is not a second character.
        return (first.0, first.1, min(first.2, first.0 == second.0 ? second.2 : second.1))
    }
    private static func rank(
        _ coarseInk: Shape, _ detailed: Shape, entries: [Entry], packed: @autoclosure () -> [UInt8], faces: [CFString]
    ) throws -> (String, Double, Double)? {
        guard entries.count > 10 else { return nil }
        try Task.checkCancellation()
        // Only the nearest coarse neighbors need rendering at exact size.
        var scores: [Double]
        if engineEnabled, let differences = FeatureRows.distances(packed(), from: coarseInk.feature),
            differences.count == entries.count
        {
            scores = entries.indices.map { index in
                let other = entries[index].shape
                return coarseInk.cost(Int(differences[index]), with: other, change: abs(log(coarseInk.ratio / other.ratio)))
            }
        } else {
            #if VOX_GLYPH_STUDY
                precondition(!engineEnabled, "Rust engine did not score the full index")
            #endif
            scores = entries.map { coarseInk.difference($0.shape) }
        }
        var near = [Int]()
        for i in scores.indices {
            if near.count == 14, let last = near.last, scores[i] >= scores[last] { continue }
            let pos = near.firstIndex(where: { scores[i] < scores[$0] }) ?? near.count
            near.insert(i, at: pos)
            if near.count > 14 { near.removeLast() }
        }
        guard let first = near.first, scores[first] < 0.57 else { return nil }
        // The coarse index uses the ordinary macOS Chinese UI font. A
        // heavier face or another installed typeface may be a better fit.
        // Always rescore the competing characters at the same time.
        for (order, style) in faces.enumerated() {
            if order > 0, let cost = near.map({ scores[$0] }).min(), cost < 0.055 { break }
            let master = CTFontCreateWithName(style, 48, nil)
            guard CTFontCopyPostScriptName(master) as String == style as String else { continue }
            for index in near {
                try Task.checkCancellation()
                let entry = entries[index]
                let span = order == 0 ? Double(entry.shape.span) : nil
                scores[index] = min(scores[index], cost(entry.scalar, font: master, against: detailed, span: span))
            }
        }
        guard let winner = scores.indices.min(by: { scores[$0] < scores[$1] }),
            let other = scores.indices.lazy.filter({ $0 != winner }).map({ scores[$0] }).min(),
            let code = Unicode.Scalar(entries[winner].scalar)
        else { return nil }
        // Preserve decisive standard measurements. For a close call we
        // need the same winner at fine resolution without the coarse score
        // shortcut. Re-render nearby rivals at each supported typeface,
        // including all previously considered candidates and physical sizes.
        let initial = scores[winner]
        if detailed.span >= 30, initial <= 0.085, other > initial,
            (other - initial < 0.048 || initial * 1.6 >= other), other > initial * 1.25,
            near.contains(winner) {
            var updated = scores
            for j in near {
                try Task.checkCancellation()
                let symbol = entries[j].scalar
                var closest = 1.0
                for name in faces {
                    let master = CTFontCreateWithName(name, 48, nil)
                    guard CTFontCopyPostScriptName(master) as String == name as String else { continue }
                    closest = min(closest, cost(symbol, font: master, against: detailed, detailed: true))
                }
                updated[j] = closest
            }
            let runner = updated.indices.lazy.filter { $0 != winner }.map { updated[$0] }.min() ?? 0
            #if GLYPH_STUDY
            print("DETAIL", String(code), initial, other, updated[winner], runner)
            #endif
            if updated[winner] <= 0.085, runner - updated[winner] >= 0.048, updated[winner] * 1.6 < runner {
                return (String(code), updated[winner], runner)
            }
        }
        return (String(code), scores[winner], other)
    }
    private static func withTiles<Output>(
        _ field: CGImage, units: Int, use: (Plane, [InkBox]) throws -> Output?
    ) throws -> Output? {
        try Task.checkCancellation()
        let w = field.width
        let h = field.height
        guard (1...32).contains(units), (22...4096).contains(w), (18...620).contains(h),
            w * h <= 1_600_000, let ctx = gray(w, h)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(field, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try withExtendedLifetime(ctx) {
            guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let edges = [Int(data[0]), Int(data[w - 1]), Int(data[(h - 1) * w]), Int(data[h * w - 1])]
            guard let low = edges.min(), let high = edges.max(), high - low <= 13, low > 174 || high < 81,
                let ink = Plane(ctx, background: (high + low) / 2), let boxes = ink.tiles(count: units)
            else { return nil }
            return try use(ink, boxes)
        }
    }

    /// Fast veto for an otherwise unchallenged OCR label. If a rendering of
    /// that label already lies within the required margin, no competing
    /// character can win by that margin. Otherwise search from pixels only.
    /// This function can never supply a letter, fix an omission or grant consent.
    static func contradicts(_ field: CGImage, label: String) throws -> Bool {
        guard (3...24).contains(label.count),
            label.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else { return false }
        let result: Bool? = try withTiles(field, units: label.utf16.count) { ink, boxes in
            for (symbol, box) in zip(label.utf16, boxes) {
                try Task.checkCancellation()
                guard let detailed = ink.shape(box, side: fine) else { continue }
                var observed = 1.0
                for style in styles {
                    let base = CTFontCreateWithName(style, 48, nil)
                    guard CTFontCopyPostScriptName(base) as String == style as String else { continue }
                    observed = min(observed, cost(symbol, font: base, against: detailed))
                    if observed < 0.048 { break }
                }
                guard observed >= 0.048, let low = ink.shape(box, side: coarse),
                    let (text, error, next) = try best(low, detailed), text.utf16.first != symbol else { continue }
                let second = min(next, observed)
                if second > 0, Match(text: text, bounds: box.rect, error: error, separation: second - error,
                                     runner: second, ratio: error / second).clear {
                    return true
                }
            }
            return false
        }
        return result == true
    }

    static func read(_ field: CGImage, units: Int) throws -> Match? {
        try withTiles(field, units: units) { ink, boxes in
            var text = ""
            var bounds = CGRect.null
            var error = 0.0
            var gap = 1.0
            var second = 1.0
            var ratio = 0.0
            for box in boxes {
                try Task.checkCancellation()
                guard let a = ink.shape(box, side: coarse), let b = ink.shape(box, side: fine),
                    let (letter, cost, next) = try best(a, b)
                else { return nil }
                text += letter
                bounds = bounds.union(box.rect)
                error = max(error, cost)
                gap = min(gap, next - cost)
                second = min(second, next)
                ratio = max(ratio, next > 0 ? cost / next : 1)
            }
            return Match(text: text, bounds: bounds, error: error, separation: gap, runner: second,
                         ratio: ratio, background: ink.background)
        }
    }
}
