import Foundation

/// Re-read one explicitly requested caption when whole-screen OCR may have
/// misread a glyph. Preserve the conflicting reading for boundary checks.
/// Only a second, exact, spatially consistent reading may enter the offer.
/// Both readings require confirmation. Neither can enable fast continuation.
enum CaptionCheck {
    static func requested(_ goal: String, in words: [WordBox]) -> String? {
        guard goal.utf8.count <= 4096, let term = FinalLabel.requested(goal),
            WordLocator.targetName(term) == term, (3...32).contains(term.count),
            !words.contains(where: { $0.text.normalized == term.normalized }),
            possible(term, in: words) != nil
        else { return nil }
        return term
    }

    private static func possible(_ term: String, in words: [WordBox]) -> WordBox? {
        let key = term.normalized
        let near = words.filter { item in
            guard item.area.valid, item.text.count <= 48 else { return false }
            let value = item.text.normalized
            return value.count == key.count && zip(value, key).filter { $0 != $1 }.count == 1
        }
        return near.count == 1 ? near.first : nil
    }

    static func combining(_ read: [WordBox], term: String, scene: Snapshot) -> Snapshot {
        guard !scene.focus.secure, !Boundary.restricted(scene.focus.bundle),
            let sample = possible(term, in: scene.words),
            !scene.words.contains(where: { $0.text.normalized == term.normalized }),
            let index = scene.words.firstIndex(of: sample), index < 219
        else { return scene }
        let hits = read.filter { $0.text.normalized == term.normalized }
        guard hits.count == 1, let found = hits.first, found.text == term, found.area == sample.area else {
            return scene
        }
        var next = scene.words
        next[index].requiresReview = true
        next.insert(WordBox(term, found.area, requiresReview: true), at: index + 1)
        return scene.withLabels(next)
    }
}
