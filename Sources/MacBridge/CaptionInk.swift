import CoreGraphics
import CoreText
import Foundation
import SailCore

/// Supplemental evidence for a *reviewed* named control. A user-supplied
/// label is a hypothesis. Only compare it with a complete printed line in
/// a uniform patch. No substitutions, visual text for a planner, or draft
/// evidence can come from this path.
enum CaptionInk {
    private struct Line {
        var x: Int
        var y: Int
        var w: Int
        var h: Int
        var light: Bool
        var samples: [UInt8]

        init?(_ image: CGImage) {
            let width = image.width, height = image.height
            guard (32...960).contains(width), (16...150).contains(height),
                let gray = Luma(image: image, maxSide: 960) else { return nil }
            let pixels = gray.pixels
            let base = Int(pixels[0])
            guard let lo = pixels.min(), let hi = pixels.max(),
                Int(hi) - Int(lo) >= 86,
                Int(hi) - base <= 8 || base - Int(lo) <= 8 else { return nil }
            let pale = Int(hi) - base <= 8
            let span = pale ? base - Int(lo) : Int(hi) - base
            var left = width, right = -1, top = height, bottom = -1
            var ink = [UInt8](repeating: 0, count: pixels.count)
            for i in pixels.indices {
                let opacity = abs(Int(pixels[i]) - base)
                let x = i % width, y = i / width
                if x < 2 || y < 2 || x >= width - 2 || y >= height - 2 {
                    guard opacity <= 8 else { return nil }
                }
                ink[i] = UInt8(min(255, (opacity * 255 + span / 2) / span))
                if ink[i] >= 40 {
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = max(bottom, y)
                }
            }
            guard left >= 4, right + 4 < width, top >= 2, bottom + 2 < height,
                (13...64).contains(bottom - top + 1), right - left >= 28 else { return nil }
            var shape = [UInt8]()
            for y in top...bottom { shape.append(contentsOf: ink[(y * width + left)...(y * width + right)]) }
            self.init(x: left, y: top, w: right - left + 1, h: bottom - top + 1, light: pale, samples: shape)
        }

        private init(x: Int, y: Int, w: Int, h: Int, light: Bool, samples: [UInt8]) {
            self.x = x
            self.y = y
            self.w = w
            self.h = h
            self.light = light
            self.samples = samples
        }

        func agrees(with other: Line, count: Int) -> Bool {
            guard w == other.w, h == other.h else { return false }
            var delta = [Int](repeating: 0, count: count)
            var mass = delta
            // Require every character to agree. A long matching prefix
            // must never hide one altered stroke at the end of the line.
            for i in samples.indices {
                let a = Int(samples[i]), b = Int(other.samples[i])
                let gap = abs(a - b)
                guard gap <= 44 else { return false }
                let k = (i % w) * count / w
                delta[k] += gap
                mass[k] += a + b
            }
            return mass.indices.allSatisfy { mass[$0] >= 4000 && delta[$0] * 40 <= mass[$0] }
        }
    }

    private static func render(_ label: String, font: CTFont, light: Bool, offset: CGFloat) -> Line? {
        let height = Int(CTFontGetSize(font))
        let w = height * (label.count + 2), h = height * 2
        guard let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: 4 * w, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.setFillColor(gray: light ? 1 : 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let text = NSAttributedString(string: label, attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: light ? 0 : 1, alpha: 1),
        ])
        canvas.textPosition = CGPoint(x: CGFloat(height) + offset, y: CGFloat(height) * 0.75)
        CTLineDraw(CTLineCreateWithAttributedString(text), canvas)
        guard let image = canvas.makeImage() else { return nil }
        return Line(image)
    }

    private static func related(_ name: String, to proposed: String) -> Bool {
        guard (3...10).contains(proposed.count), (3...10).contains(name.count),
            proposed.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }),
            name.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else { return false }
        if name.count == proposed.count {
            return zip(name, proposed).filter { $0 != $1 }.count == 1
        }
        return name.count + 1 == proposed.count && (proposed.hasPrefix(name) || proposed.hasSuffix(name))
    }

    /// The first pass must already have identified almost the entire label.
    /// Use only the pixels of the displayed caption, never an editor's contents.
    static func suggestions(_ label: String, in image: CGImage, words: [WordBox]) throws -> [WordBox] {
        guard (3...10).contains(label.count) else { return [] }
        let width = Double(image.width), height = Double(image.height)
        let candidates = words.filter {
            $0.area.valid && $0.area.h * height <= 70 && related($0.text.normalized, to: label)
        }
        guard (1...5).contains(candidates.count) else { return [] }
        var result = [WordBox]()
        for sample in candidates {
            try Task.checkCancellation()
            let n = label.count, seen = sample.text.normalized.count
            let advance = sample.area.w * width / Double(seen)
            guard (12...69).contains(advance) else { continue }
            let area = Patch(around: sample.area.center,
                width: sample.area.w + advance * (seen == n ? 2.4 : 3.2) / width,
                height: sample.area.h * 1.82)
            guard let crop = image.part(area), let measured = Line(crop) else { continue }
            let pitch = Double(measured.w) / Double(n)
            guard (14...54).contains(pitch), (0.72...1.26).contains(Double(measured.h) / pitch),
                abs(advance - pitch) < pitch * 0.39 else { continue }
            let areaInPixels = area.rect(in: CGRect(x: 0, y: 0, width: width, height: height)).integral
            let region = Patch((areaInPixels.minX + Double(measured.x)) / width,
                               (areaInPixels.minY + Double(measured.y)) / height,
                               Double(measured.w) / width, Double(measured.h) / height)
            guard region.valid, sample.area.contains(region.center),
                !result.contains(where: { $0.area.center.distance(to: region.center) < 0.006 }) else { continue }
            let guess = Int(pitch.rounded())
            match: for step in [0, 1, -1, 2] {
                let size = guess + step
                for face in ["PingFangSC-Regular", "PingFangSC-Medium", "PingFangSC-Semibold", "HiraginoSansGB-W3"] {
                    try Task.checkCancellation()
                    let font = CTFontCreateWithName(face as CFString, CGFloat(size), nil)
                    guard CTFontCopyPostScriptName(font) as String == face else { continue }
                    for shift in [0.0, 0.5, 0.25, 0.75] {
                        if let reference = render(label, font: font, light: measured.light, offset: shift),
                            measured.agrees(with: reference, count: n) {
                            result.append(WordBox(label, region, requiresReview: true))
                            break match
                        }
                    }
                }
            }
        }
        return result
    }
}

extension MacSurface: CaptionReviewing {
    public func printedCaptions(_ literal: String, in scene: Snapshot) async throws -> [WordBox] {
        guard let image = scene.image, !scene.focus.secure,
            !Boundary.restricted(scene.focus.bundle) else { return [] }
        let search = Task.detached(priority: .userInitiated) {
            try CaptionInk.suggestions(literal, in: image, words: scene.words)
        }
        return try await withTaskCancellationHandler(operation: { try await search.value }, onCancel: { search.cancel() })
    }
}
