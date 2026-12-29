import CoreGraphics
import Foundation
import SailCore
import Vision

extension TextVision {
    /// Reuses the same process-local font index on the first actual read.
    @discardableResult public static func prepareForShortDraft() -> Task<Int, Never> {
        HanInk.prepareRegular()
    }

    /// Scale only a local area. Output is never written to disk or used as a new coordinate space.
    public static func enlarge(_ image: CGImage, area: Patch, factor: Int) -> CGImage? {
        enlarged(image, area: area, ratio: Double(factor))
    }
    static func enlarged(_ image: CGImage, area: Patch, ratio: Double, aspect: Double = 1) -> CGImage? {
        guard (0.75...6).contains(ratio), (0.75...1.5).contains(aspect), let crop = image.part(area),
            Double(crop.width) * ratio * aspect <= 4096, Double(crop.height) * ratio <= 4096
        else { return nil }
        let w = Int((Double(crop.width) * ratio * aspect).rounded())
        let h = Int((Double(crop.height) * ratio).rounded())
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
    /// Preserve every pixel in an unusually wide, short field. The added
    /// margin is the measured background. OCR must still return a word inside
    /// the *original* field. A partial crop must never remove a conflicting mark.
    static func withFieldMargin(
        _ field: CGImage, ratio: Double, background: Int,
        read: (CGImage) throws -> [WordBox]
    ) throws -> [WordBox]? {
        let margin = 48
        guard (0...255).contains(background), (1...3).contains(ratio),
            field.width <= 4096, field.height <= 620 else { return nil }
        let w = Int((Double(field.width) * ratio).rounded())
        let h = Int((Double(field.height) * ratio).rounded())
        let width = w + margin * 2
        let height = h + margin * 2
        guard width <= 4096, height <= 2048,
            let canvas = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        let body = CGRect(x: margin, y: margin, width: w, height: h)
        canvas.setFillColor(gray: CGFloat(background) / 255, alpha: 1)
        canvas.fill(full)
        canvas.interpolationQuality = .high
        canvas.draw(field, in: body)
        guard let frame = canvas.makeImage() else { return nil }
        return try read(frame).map { word in
            let seen = word.area.rect(in: full)
            let inside = seen.intersection(body)
            guard !inside.isNull, !inside.isEmpty, body.contains(word.area.center.inRect(full)) else {
                return WordBox(word.text, .full, requiresReview: true)
            }
            let area = Patch(
                (inside.minX - body.minX) / body.width, (inside.minY - body.minY) / body.height,
                inside.width / body.width, inside.height / body.height)
            return WordBox(word.text, area, requiresReview: word.requiresReview)
        }
    }
    public static func controls(_ image: CGImage) -> [Patch] {
        guard let plane = Luma(image: image, maxSide: 1536) else { return [] }
        return coalesce(plane.outlines(limit: 160))
    }

    // Two sides of one thick border can each produce a closed outline. Collapse
    // nested, almost identical rectangles before estimating label density.
    static func coalesce(_ regions: [Patch]) -> [Patch] {
        var list = [Patch]()
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        for area in regions where area.valid {
            let box = area.rect(in: unit)
            if !list.contains(where: { other in
                let intersection = box.intersection(other.rect(in: unit))
                let shared = intersection.width * intersection.height
                return shared > 0.81 * max(other.w * other.h, area.w * area.h)
            }) {
                list.append(area)
            }
        }
        return list
    }
}

extension TextVision {
    public static func refine(_ term: String, scene: Snapshot) async throws -> [WordBox] {
        guard let picture = scene.image, !scene.focus.secure, !Boundary.restricted(scene.focus.bundle) else {
            return scene.words
        }
        let work = Task.detached(priority: .userInitiated) {
            try supplement(term: term, words: scene.words, image: picture)
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    /// An approximate spelling can select where to look again, never where to click.
    /// Only a new exact reading may be added. The original observations remain available.
    public static func supplement(term: String, words: [WordBox], image: CGImage) throws -> [WordBox] {
        let label = WordLocator.targetName(term)
        let sought = label.normalized
        guard !sought.isEmpty, sought.count <= 80, !words.contains(where: { $0.text.normalized == sought }) else {
            return words
        }
        var result = words
        func append(_ area: Patch) {
            guard area.valid,
                !result.contains(where: {
                    $0.text.normalized == sought && $0.area.center.distance(to: area.center) < 0.009
                })
            else { return }
            result.append(WordBox(label, area, requiresReview: true))
        }
        let fields = ["空白输入框", "空输入框", "空白文本框", "emptyfield"]
        let numeric = sought.count <= 2 && sought.utf8.allSatisfy({ (48...57).contains($0) })
        if numeric || fields.contains(sought) {
            let candidates = controls(image).filter { box in
                let w = box.w * Double(image.width)
                let h = box.h * Double(image.height)
                guard w >= 19, h >= 13, h <= 236 else { return false }
                return numeric ? 0.76...4.5 ~= w / h : 3.8...22 ~= w / h
            }
            guard candidates.count <= 26 else { return words }
            for region in candidates {
                try Task.checkCancellation()
                if words.contains(where: { region.contains($0.area.center) && !$0.text.trimmed.isEmpty }) { continue }
                if numeric {
                    guard let resized = enlarge(image, area: region, factor: 2) else { continue }
                    let letters = try read(resized)
                    guard letters.count == 1, letters[0].text.normalized == sought,
                        letters[0].area.center.distance(to: Spot(0.5, 0.5)) < 0.27
                    else { continue }
                    append(region)
                } else {
                    // Blank, bounded, wide rectangles are only suggestions. Always require a human review.
                    let inner = Patch(around: region.center, width: region.w * 0.91, height: region.h * 0.65)
                    guard let piece = image.part(inner), let map = Luma(image: piece, maxSide: 300),
                        let lo = map.pixels.min(), let hi = map.pixels.max(), Int(hi) - Int(lo) < 14
                    else { continue }
                    append(region)
                }
            }
        } else if sought.count >= 2 {
            let fragments = try menuCandidates(sought, words: words, image: image)
            for found in fragments { append(found) }
            let near = words.filter { element in
                let text = element.text.normalized
                guard text.count == sought.count, element.area.h * Double(image.height) <= 64 else { return false }
                return zip(text, sought).filter({ $0 != $1 }).count == 1
            }
            guard near.count <= 5 else { return result }
            for sample in near {
                var matched = false
                // A tight crop at native resolution preserves thin strokes on
                // Retina displays. Try it before interpolating larger glyphs.
                for (padding, vertical, rate) in [
                    (1.30, 1.70, 1), (1.40, 1.80, 2), (1.35, 1.35, 3), (1.8, 1.8, 4), (1.5, 4.0, 4), (2.2, 2.2, 2),
                    (1.15, 1.15, 5),
                ] {
                    try Task.checkCancellation()
                    let area = Patch(
                        around: sample.area.center, width: sample.area.w * padding, height: sample.area.h * vertical)
                    guard let crop = enlarge(image, area: area, factor: rate) else { continue }
                    let words = try read(crop)
                    guard
                        words.contains(where: {
                            $0.text.normalized == sought && $0.area.center.distance(to: Spot(0.5, 0.5)) < 0.3
                        })
                    else { continue }
                    matched = true
                    break
                }
                if matched { append(sample.area) }
            }
        }
        return result
    }
}

extension TextVision {
    static func editorCrop(_ scene: Snapshot) -> (Patch, CGImage)? {
        let frame = scene.monitor.bounds
        guard !scene.focus.secure, !Boundary.restricted(scene.focus.bundle),
            scene.focus.textFocus == true, let image = scene.image,
            case .bounds(let area) = scene.focus.editorArea,
            !area.isEmpty, frame.contains(area), !frame.isInfinite, !frame.isEmpty
        else { return nil }
        let region = Patch(
            (area.minX - frame.minX) / frame.width, (area.minY - frame.minY) / frame.height,
            area.width / frame.width, area.height / frame.height)
        guard region.valid, let field = image.part(region) else { return nil }
        return (region, field)
    }

    public static func printConflict(_ scene: Snapshot, reported: WordBox) async throws -> Bool {
        guard !reported.requiresReview, scene.words.contains(where: {
            $0.text == reported.text && $0.area == reported.area && !$0.requiresReview
        }), let (_, field) = editorCrop(scene) else { return false }
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try HanInk.contradicts(field, label: reported.text)
        }
        return try await withTaskCancellationHandler(operation: {
            let different = try await worker.value
            try Task.checkCancellation()
            return different
        }, onCancel: { worker.cancel() })
    }

    /// Re-read a single editor with no vocabulary or desired string. Keep all
    /// readings separate so the caller can reject conflicts or another row.
    public static func inspectEditor(
        in scene: Snapshot, verifiedUTF16 length: Int, trailingSymbol: Bool = false, brief: Bool = false
    ) async throws -> [WordBox] {
        guard (brief ? (1...24) : (2...192)).contains(length),
            !trailingSymbol || (!brief && (4...34).contains(length)),
            let (region, field) = editorCrop(scene)
        else { return [] }
        try Task.checkCancellation()
        let standby = RecognitionStartup.standby(for: field, fieldUnits: length, hasSymbol: trailingSymbol, brief: brief)
        let results = try await FrameRead.run(
            after: brief ? 3500 : 1800, limit: standby == nil ? 55_000 : RecognitionStartup.readDeadline,
            primary: { try fieldWords(field, length: length, trailingSymbol: trailingSymbol, brief: brief) }, standby: standby)
        try Task.checkCancellation()
        return results.map {
            WordBox($0.text, region.projecting($0.area), requiresReview: $0.requiresReview)
        }
    }

    /// The standby process receives only this crop, the verified UTF-16
    /// length and the kind of check. Both processes run the complete review
    /// independently. Never combine one pass from each reader.
    static func fieldWords(
        _ field: CGImage, length: Int, trailingSymbol: Bool, brief: Bool
    ) throws -> [WordBox] {
        func observe(_ factor: Double, aspect: Double = 1) throws -> [WordBox]? {
            guard let zoom = enlarged(field, area: .full, ratio: factor, aspect: aspect) else { return nil }
            return try readSingle(zoom)
        }
        if brief {
            guard !trailingSymbol, (1...24).contains(length),
                let measured = try HanInk.read(field, units: length), measured.clear else { return [] }
            try Task.checkCancellation()
            func withMargin(_ factor: Double) throws -> [WordBox]? {
                try withFieldMargin(field, ratio: factor, background: measured.background, read: { try readSingle($0) })
            }
            let largeLetter = length == 1 && measured.bounds.height >= 32 && field.width >= 7 * field.height
            let labels: [WordBox]
            if largeLetter {
                labels = try EditorReads.shortHan(units: length, reduceLarge: true) { factor in
                    if factor < 1 { return try observe(factor) }
                    if let padded = try withMargin(factor), !padded.isEmpty { return padded }
                    return try observe(factor)
                }
            } else {
                labels = try EditorReads.shortHan(units: length, extra: withMargin) { try observe($0) }
            }
            let size = CGRect(x: 0, y: 0, width: field.width, height: field.height)
            guard labels.count == 3, labels.allSatisfy({ item in
                let reading = item.area.rect(in: size)
                let common = measured.bounds.intersection(reading)
                return !common.isEmpty && common.width >= 0.7 * measured.bounds.width
                    && common.height >= 0.6 * measured.bounds.height
                    && item.text.utf16.elementsEqual(measured.text.utf16)
            }) else { return [] }
            return labels
        }
        if trailingSymbol {
            guard (4...34).contains(length),
                let match = try ColorGlyph.recognize(field), match.confident,
                let left = ColorGlyph.leadingRegion(of: field, before: match)
            else { return [] }
            let text = try EditorReads.complete(verifiedUTF16: length - 2) { factor in
                guard let view = enlarged(left, area: .full, ratio: factor) else { return nil }
                return try readSingle(view)
            }
            return ColorGlyph.attaching(match, within: .full, width: field.width, height: field.height, to: text)
        }
        return try EditorReads.complete(verifiedUTF16: length, varyWidth: { try observe($0, aspect: $1) }) {
            try observe($0)
        }
    }
}
