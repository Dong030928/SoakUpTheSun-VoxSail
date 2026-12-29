import CoreGraphics
import CoreText
import Foundation

/// Read one compact, colored symbol. This matcher has no vocabulary input
/// from the planner, the original instruction, or the expected field value.
/// The index consists of small color measurements of the system font and
/// is created lazily. Neither the font nor glyph images are shipped or saved.
enum ColorGlyph {
    private static let side = 16
    struct Result: Sendable {
        let value: String
        let bounds: CGRect
        let distance: Double
        let runnerUp: Double
        var dark = false
        // A second projection can resolve a uniquely separated, but
        // slightly distorted shape. It must not resolve a close tie.
        var canRecheck: Bool {
            !confident && distance <= 0.095 && runnerUp - distance >= 0.065 && distance * 2 < runnerUp
        }
        func checked(with integrated: Result?) -> Result {
            guard canRecheck, let integrated, integrated.confident, value == integrated.value,
                bounds == integrated.bounds, dark == integrated.dark
            else { return self }
            return integrated
        }
        var confident: Bool {
            distance <= 0.065 && runnerUp - distance >= 0.045 && distance * 2 < runnerUp
        }
    }
    private struct Signature: Sendable {
        let samples: [Float]
        let area: [Float]
        let ratio: Double
        let box: CGRect
        let dark: Bool

        func distance(to candidate: Self, integrated: Bool) -> Double {
            guard abs(log(ratio / candidate.ratio)) < 0.23 else { return 1 }
            var sum: Float = 0
            let samples = integrated ? self.area : self.samples
            let reference = integrated ? candidate.area : candidate.samples
            let n = samples.count
            for i in 0..<n {
                sum += abs(samples[i] - reference[i])
            }
            return Double(sum) / Double(n) + 0.1 * abs(log(ratio / candidate.ratio))
        }
    }

    private static let library: [(key: String, data: Signature)] = {
        var list: [(String, Signature)] = []
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 48, nil)
        let chars = [0x203c...0x3299, 0x1F000...0x1FAFF]
        for range in chars {
            for code in range {
                guard let scalar = Unicode.Scalar(code), scalar.properties.isEmoji,
                    !scalar.properties.isEmojiModifier, !(0x1F1E6...0x1F1FF).contains(code)
                else { continue }
                let token = String(scalar)
                if let item = autoreleasepool(invoking: { render(token, font: font) }) {
                    list.append((token, item))
                }
            }
        }
        return list
    }()

    private static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let color = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: color, bitmapInfo: format)
    }
    private static func render(_ value: String, font: CTFont, dark: Bool = false) -> Signature? {
        let size = Int(CTFontGetSize(font).rounded())
        let width = size * 2
        guard let buffer = bitmap(width, width) else { return nil }
        buffer.setFillColor(gray: dark ? 0.12 : 1, alpha: 1)
        buffer.fill(CGRect(x: 0, y: 0, width: width, height: width))
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs))
        buffer.textPosition = CGPoint(x: size / 2, y: size * 2 / 3)
        CTLineDraw(line, buffer)
        return measure(buffer)
    }

    /// Measure only the colorful foreground. Body text, scrollbars, and
    /// different near-neutral backgrounds must not turn into color matches.
    private static func measure(_ pixels: CGContext) -> Signature? {
        guard let values = pixels.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = pixels.width
        let height = pixels.height
        let stride = pixels.bytesPerRow
        var left = width
        var right = -1
        var top = height
        var bottom = -1
        var count = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + x * 4
                let r = values[i]
                let g = values[i + 1]
                let b = values[i + 2]
                guard max(r, g, b) - min(r, g, b) >= 36, max(r, g, b) >= 85 else { continue }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                count += 1
            }
        }
        let w = right - left + 1
        let h = bottom - top + 1
        guard (10...128).contains(w), (10...128).contains(h), count >= 75,
            count * 5 >= w * h, left >= 1, top >= 1, right + 1 < width, bottom + 1 < height,
            max(w, h) <= min(w, h) * 2
        else { return nil }
        var output = [Float](repeating: 0, count: side * side * 3)
        guard w >= side, h >= side else { return nil }
        // A system window capture can put just part of a pixel into a
        // grid cell. Keep both center samples and exact overlap integrals.
        var area = output
        let gain = 1 / (255 * Float(w * h))
        var total = [Int](repeating: 0, count: side * side)
        var low = 255
        var high = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = (top + y) * stride + (left + x) * 4
                let j = ((2 * y + 1) * side / (2 * h)) * side + ((2 * x + 1) * side / (2 * w))
                let r = Int(values[i])
                let g = Int(values[i + 1])
                let b = Int(values[i + 2])
                if max(r, g, b) - min(r, g, b) >= 26 {
                    output[j * 3] += Float(r)
                    output[j * 3 + 1] += Float(g)
                    output[j * 3 + 2] += Float(b)
                    let x0 = x * side
                    let x1 = x0 + side
                    let y0 = y * side
                    let y1 = y0 + side
                    for row in y0 / h...(y1 - 1) / h {
                        let dy = min(y1, (row + 1) * h) - max(y0, row * h)
                        for col in x0 / w...(x1 - 1) / w {
                            let dx = min(x1, (col + 1) * w) - max(x0, col * w)
                            let weight = Float(dx * dy) * gain
                            let offset = (row * side + col) * 3
                            area[offset] += Float(r) * weight
                            area[offset + 1] += Float(g) * weight
                            area[offset + 2] += Float(b) * weight
                        }
                    }
                    let brightness = (r + 2 * g + b) / 4
                    high = max(high, brightness)
                    low = min(low, brightness)
                }
                total[j] += 1
            }
        }
        guard high - low >= 45 else { return nil }
        for j in total.indices {
            guard total[j] > 0 else { return nil }
            let scale = 1 / (255 * Float(total[j]))
            for c in 0...2 { output[j * 3 + c] *= scale }
        }
        return Signature(
            samples: output, area: area, ratio: Double(w) / Double(h),
            box: CGRect(x: left, y: top, width: w, height: h), dark: values[0] < 100)
    }
    static func recognize(_ image: CGImage) throws -> Result? {
        let w = image.width
        let h = image.height
        guard (18...4096).contains(w), (18...640).contains(h), w * h <= 1_200_000,
            let context = bitmap(w, h)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = measure(context) else { return nil }
        try Task.checkCancellation()
        guard let first = try match(data, integrated: false) else { return nil }
        if !first.canRecheck { return first }
        return first.checked(with: try match(data, integrated: true))
    }
    private static func match(_ data: Signature, integrated: Bool) throws -> Result? {
        let all = library
        var scores = all.map { data.distance(to: $0.data, integrated: integrated) }
        let nearest = scores.indices.sorted { scores[$0] < scores[$1] }.prefix(12)
        guard let leader = nearest.first, scores[leader] < 0.24 else { return nil }
        // The same glyph can lose highlights and thin strokes when drawn at
        // a small size. Re-render the closest alternatives including rivals,
        // and retain every other candidate in the final margin calculation.
        let span = max(data.box.width, data.box.height)
        for i in nearest {
            try Task.checkCancellation()
            let entry = all[i]
            let predicted = Int((48 * span / max(entry.data.box.width, entry.data.box.height)).rounded())
            guard (16...96).contains(predicted) else { continue }
            for size in (predicted - 2)...(predicted + 2) {
                let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(size), nil)
                guard let refined = render(entry.key, font: font, dark: data.dark) else { continue }
                scores[i] = min(scores[i], data.distance(to: refined, integrated: integrated))
            }
        }
        try Task.checkCancellation()
        guard let winner = scores.indices.min(by: { scores[$0] < scores[$1] }),
            let next = scores.indices.lazy.filter({ $0 != winner }).map({ scores[$0] }).min()
        else { return nil }
        return Result(
            value: all[winner].key, bounds: data.box, distance: scores[winner], runnerUp: next, dark: data.dark)
    }
}
