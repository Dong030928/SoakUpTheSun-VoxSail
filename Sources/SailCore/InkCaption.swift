import CoreText
import Foundation

/// A caption has two short animations around the same unchanged characters.
/// Compute the edit script when the text changes, including interior matches
/// (for instance, two corrections separated by an unchanged paragraph).
final class InkCaptionEdit: Equatable, Sendable {
    static let empty = InkCaptionEdit(from: "", to: "")
    static func == (lhs: InkCaptionEdit, rhs: InkCaptionEdit) -> Bool {
        lhs === rhs || (lhs.original == rhs.original && lhs.revised == rhs.revised)
    }
    let original: String
    let revised: String
    let erase: TimeInterval
    let write: TimeInterval
    var duration: TimeInterval { erase + write }

    private struct Side: Equatable, Sendable {
        let glyphs: [Character]
        let changes: [Int]
        private let advances: [Double]
        var extent: Double { advances.last ?? 0 }

        init(glyphs: [Character], changes: [Int]) {
            self.glyphs = glyphs
            self.changes = changes
            guard !changes.isEmpty else { advances = []; return }
            // Measure just the changed graphemes with the display font.
            // Each grapheme remains atomic, even across fallback fonts,
            // a ligature or a multi-scalar emoji. Clamp bidi line jumps.
            let text = String(changes.map { glyphs[$0] })
            let font = InkCaptionEdit.font(size: CGFloat(LetterSize.normal.points))
            let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let em = CTFontGetSize(font)
            var widths = [Double]()
            widths.reserveCapacity(changes.count)
            var offset = 0, total = 0.0
            var left = CTLineGetOffsetForStringIndex(line, 0, nil)
            for index in changes {
                let glyph = glyphs[index]
                offset += String(glyph).utf16.count
                let right = CTLineGetOffsetForStringIndex(line, offset, nil)
                let advance = min(1.18, max(0.32, Double(abs(right - left) / em)))
                total += glyph.isNewline ? 1.12 : sqrt(advance)
                widths.append(total)
                left = right
            }
            advances = widths
        }

        // Long paragraphs progress in larger groups. A one-character
        // correction never waits for an unchanged paragraph to be drawn.
        var duration: TimeInterval { min(0.57, 0.24 * log1p(extent / 12)) }

        func count(at fraction: Double) -> Int {
            let position = extent * fraction
            var lo = 0, hi = advances.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if advances[mid] <= position { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        func showing(_ count: Int, full: String) -> String {
            guard count < changes.count else { return full }
            if changes.count == glyphs.count { return String(glyphs.prefix(max(0, count))) }
            var result = ""
            result.reserveCapacity(full.utf8.count)
            var start = 0
            for index in changes.dropFirst(max(0, count)) {
                if index > start { result.append(contentsOf: glyphs[start..<index]) }
                start = index + 1
            }
            result.append(contentsOf: glyphs[start...])
            return result
        }
    }
    private let before: Side
    private let after: Side
    private let prefixes: [String]?

    static func font(size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    init(from old: String, to new: String) {
        original = old
        revised = new
        if old.isEmpty {
            let glyphs = Array(new)
            before = Side(glyphs: [], changes: [])
            after = Side(glyphs: glyphs, changes: Array(glyphs.indices))
            erase = 0
            write = after.duration
            if glyphs.count <= 24 && new.utf8.count <= 96 {
                var buffer = "", frames = [""]
                for character in glyphs {
                    buffer.append(character)
                    frames.append(buffer)
                }
                prefixes = frames
            } else {
                prefixes = nil
            }
            return
        }
        prefixes = nil
        let a = Array(old), b = Array(new)
        let head = zip(a, b).prefix(while: ==).count
        let tail = zip(a.dropFirst(head).reversed(), b.dropFirst(head).reversed()).prefix(while: ==).count
        let removed = head..<(a.count - tail), inserted = head..<(b.count - tail)
        if removed.isEmpty || inserted.isEmpty {
            before = Side(glyphs: a, changes: Array(removed))
            after = Side(glyphs: b, changes: Array(inserted))
        } else {
            let delta = b[inserted].difference(from: a[removed])
            func offset(_ change: CollectionDifference<Character>.Change) -> Int {
                switch change {
                case .insert(let index, _, _), .remove(let index, _, _): return head + index
                }
            }
            before = Side(glyphs: a, changes: delta.removals.map(offset).sorted())
            after = Side(glyphs: b, changes: delta.insertions.map(offset).sorted())
        }
        erase = before.duration * 0.4
        write = after.duration
    }

    func render(at elapsed: TimeInterval) -> String {
        guard elapsed < duration else { return revised }
        if elapsed <= 0 { return original }
        if elapsed < erase {
            let remaining = before.count(at: 1 - elapsed / erase)
            return before.showing(remaining, full: original)
        }
        guard write > 0 else { return revised }
        let written = after.count(at: (elapsed - erase) / write)
        if let prefixes { return prefixes[written] }
        return after.showing(written, full: revised)
    }
}
