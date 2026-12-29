import Foundation
import SailCore

/// A truncated OCR result is never proof and never repaired. If a system
/// length check positively excludes that reading, ask for a new sample at a
/// different scale. An ambiguous reading, incompatible omissions or *any*
/// conflicting full-length value closes the check. No majority voting.
package enum EditorReads {
    package static let scales: [Double] = [2, 1.5, 1.25, 2.5, 3]
    // Keep the last pass at a different height. Reusing the same height
    // for every shape can repeat a systematic omission in a wide editor.
    package static let shapes: [(scale: Double, aspect: Double)] = [
        (1.5, 0.92), (1.5, 1.28), (1.5, 1.12), (1.5, 0.78), (1.25, 1.12),
    ]
    package static func complete(
        verifiedUTF16 length: Int, varyWidth: ((Double, Double) throws -> [WordBox]?)? = nil,
        sample: (Double) throws -> [WordBox]?
    ) throws -> [WordBox] {
        guard (2...192).contains(length) else { return [] }
        var result = [WordBox]()
        var incomplete: String?
        var location: CGRect?
        // A native-resolution reading can retain a thin character that
        // interpolation lost. Only use these extra passes for a single
        // consistent omission AND one complete observation in this field.
        let native: [Double] = [1, 1.75]
        let startWidth = scales.count + native.count
        for index in 0..<(startWidth + shapes.count) {
            try Task.checkCancellation()
            let candidate: [WordBox]?
            if index < scales.count {
                candidate = try sample(scales[index])
            } else if index < startWidth {
                guard (4...32).contains(length), let text = result.first?.text, incomplete != nil,
                    text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) })
                else { continue }
                candidate = try sample(native[index - scales.count])
            } else {
                // Small horizontal resamplings change how tightly packed
                // strokes are perceived, without cutting or replacing any
                // glyph. Only use them for an otherwise consistent, short
                // Chinese row when the normal scales were inconclusive.
                guard let varyWidth, (4...32).contains(length), let incomplete,
                    incomplete.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) })
                else { return [] }
                let shape = index - startWidth
                guard !result.isEmpty || shape + 1 < shapes.count else { return [] }
                candidate = try varyWidth(shapes[shape].scale, shapes[shape].aspect)
            }
            // A large field may only fit the smaller supported scales.
            guard let rows = candidate else { continue }
            try Task.checkCancellation()
            guard rows.count == 1, let row = rows.first, !row.requiresReview,
                !row.text.isEmpty, row.area.valid
            else { return [] }
            let box = row.area.rect(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let overlap = location?.intersection(box) ?? box
            guard !overlap.isEmpty else { return [] }
            location = overlap
            switch row.text.utf16.count {
            case length:
                if let earlier = result.first, !row.text.utf16.elementsEqual(earlier.text.utf16) { return [] }
                result.append(row)
            case length - 1 where length >= 3:
                if let earlier = incomplete, !row.text.utf16.elementsEqual(earlier.utf16) { return [] }
                incomplete = row.text
            default: return []
            }
            if let incomplete, let full = result.first?.text, !isOneOmission(incomplete, of: full) { return [] }
            if result.count == 2 { return result }
        }
        return []
    }
    /// Arbitrary short words or digits are too easy to confuse. For a
    /// measured Han fragment require three separate, complete readings
    /// with a shared location. No omission or disagreement is repairable.
    static func shortHan(
        units: Int, extra: ((Double) throws -> [WordBox]?)? = nil, reduceLarge: Bool = false,
        sample: (Double) throws -> [WordBox]?
    ) throws -> [WordBox] {
        guard (1...24).contains(units) else { return [] }
        var common = CGRect(x: 0, y: 0, width: 1, height: 1)
        var labels: [WordBox] = []
        // Large single glyphs can fall outside Vision's text size range
        // when enlarged. Keep the original frame intact at two smaller
        // ratios, and only supplement an earlier real observation.
        let shrink: [Double] = units == 1 && reduceLarge ? [0.875, 0.75] : []
        let regular = scales + [1, 1.75] + shrink
        // Additional margins can only fill a missing observation. They
        // never override a conflict encountered at any preceding scale.
        let additional: [Double]
        switch units {
        case 1 where extra != nil: additional = [1, 1.25, 1.5, 2]
        case 2 where extra != nil: additional = [1.5, 1, 1.25, 2, 1.75]
        default: additional = []
        }
        var observed = Set<Double>()
        for (index, scale) in (regular + additional).enumerated() {
            try Task.checkCancellation()
            if !shrink.isEmpty && index == regular.count - shrink.count && labels.isEmpty { return [] }
            if units == 2 && index >= regular.count {
                // A pair needs evidence from the unpadded field and three
                // distinct scales. Fill gaps only, never re-count a hit.
                guard !labels.isEmpty else { return [] }
                if observed.contains(scale) { continue }
            }
            let readings = try index < regular.count ? sample(scale) : extra?(scale)
            guard let words = readings, !words.isEmpty else { continue }
            guard words.count == 1, let word = words.first, !word.requiresReview,
                word.area.valid, word.text.utf16.count == units,
                word.text.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) })
            else { return [] }
            if let first = labels.first, !first.text.utf16.elementsEqual(word.text.utf16) { return [] }
            common = common.intersection(word.area.rect(in: CGRect(x: 0, y: 0, width: 1, height: 1)))
            guard !common.isEmpty else { return [] }
            labels.append(word)
            if units == 2 { observed.insert(scale) }
            if labels.count == 3 { return labels }
        }
        return []
    }
    private static func isOneOmission(_ shorter: String, of longer: String) -> Bool {
        guard shorter.count + 1 == longer.count else { return false }
        let position = zip(shorter, longer).prefix { $0.0 == $0.1 }.count
        let suffix = longer.dropFirst(position)
        guard let missing = suffix.first, !missing.isWhitespace else { return false }
        return shorter.dropFirst(position).utf16.elementsEqual(suffix.dropFirst().utf16)
    }
}
