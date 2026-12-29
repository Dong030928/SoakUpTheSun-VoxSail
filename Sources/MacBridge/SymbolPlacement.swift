import CoreGraphics
import Foundation
import SailCore

extension ColorGlyph {
    /// Keep the exact pixels to the left of the detected component, with
    /// the same image extent and coordinate system. The glyph is read as
    /// color, so OCR must not also count it as a letter or punctuation mark.
    static func leadingRegion(of field: CGImage, before match: Result) -> CGImage? {
        let w = field.width
        let h = field.height
        let cut = Int(match.bounds.minX)
        guard match.confident, cut > 20, cut < w, w <= 4096, h <= 640,
            let left = field.cropping(to: CGRect(x: 0, y: 0, width: cut, height: h)),
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // Reject visible material beyond the glyph before isolating the
        // text. A narrow vertical caret alone is allowed next to the ink.
        context.draw(field, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let body = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let start = Int(match.bounds.maxX + 0.12 * match.bounds.height)
        let baseline = body[0]
        guard h > 8, start < w - 3, baseline > 218 || baseline < 50 else { return nil }
        var lineMin = w
        var lineMax = -1
        for y in 3..<(h - 3) {
            for x in start..<(w - 3) {
                let offset = y * context.bytesPerRow + x * 4
                if abs(Int(body[offset + 1]) - Int(baseline)) > 65 {
                    lineMin = min(lineMin, x)
                    lineMax = max(lineMax, x)
                }
            }
        }
        guard lineMax < 0 || (lineMin < start + 8 && lineMax - lineMin <= 2) else { return nil }
        context.setFillColor(gray: match.dark ? 0.12 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(left, in: CGRect(x: 0, y: 0, width: cut, height: h))
        return context.makeImage()
    }

    /// Only accept one glyph immediately following a single short, neutral
    /// run of text. Two independently read text lines must agree. The
    /// navigator rechecks the literal and the caret, and asks for approval.
    static func attaching(
        _ match: Result, within editor: Patch, width: Int, height: Int, to text: [WordBox]
    ) -> [WordBox] {
        guard match.confident, match.value.unicodeScalars.count == 1,
            let scalar = match.value.unicodeScalars.first, scalar.value > 0xffff,
            scalar.properties.isEmojiPresentation, !scalar.properties.isEmojiModifier,
            width > 0, height > 0, editor.valid, text.count == 2,
            let row = text.first?.text, (2...32).contains(row.utf16.count), row == row.trimmed,
            row.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " })
        else { return [] }
        let image = CGRect(x: 0, y: 0, width: width, height: height)
        let glyph = match.bounds
        guard image.contains(glyph), !glyph.isEmpty else { return [] }
        var rows = [WordBox]()
        for word in text {
            guard !word.requiresReview, word.text.utf16.elementsEqual(row.utf16), word.area.valid else { return [] }
            let patch = Patch(
                (word.area.x - editor.x) / editor.w, (word.area.y - editor.y) / editor.h,
                word.area.w / editor.w, word.area.h / editor.h)
            guard patch.valid else { return [] }
            let area = patch.rect(in: image)
            let h = area.height
            // A header, a symbol in another row, a logo or a separated icon
            // cannot complete the line. Allow a small overhang of the OCR box.
            guard (0.45 * h...1.55 * h).contains(glyph.height),
                (0.38 * h...1.6 * h).contains(glyph.width),
                abs(area.midY - glyph.midY) < 0.35 * h,
                (-0.35 * h...0.55 * h).contains(glyph.minX - area.maxX)
            else { return [] }
            let both = area.union(glyph)
            let total = Patch(
                both.minX / image.width, both.minY / image.height,
                both.width / image.width, both.height / image.height)
            rows.append(WordBox(row + match.value, editor.projecting(total)))
        }
        return rows
    }
}
