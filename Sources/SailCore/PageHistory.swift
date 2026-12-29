import CoreGraphics
import Foundation

/// Rank already admissible pages only. The thumbnail remains the sole retained
/// picture. Neither the per-process equality keys nor the task ID go on the wire.
enum PageHistory {
    static let memoryLimit = 8_000_000
    static let thumbnailLimit = 450_000
    static let automaticLimit = 850_000
    // The existing look_back tool accepts up to four IDs. This is a wire
    // constraint, not a target number of pictures to send or retain.
    static let comparisonWidth = 4
    private static let previewReserve = thumbnailLimit / 2
    private static func capacity(live: Bool) -> Int {
        // Reserve enough useful resolution for each future capture, even
        // after a run of tiny, nearly blank frames.
        live ? memoryLimit / previewReserve : comparisonWidth * 2
    }

    static func freshness(_ cadence: Cadence) -> TimeInterval {
        let timing = cadence.normalized
        let activity = max(timing.watchSeconds, timing.trackingSeconds)
        return TimeInterval(timing.idleSeconds > 0 ? min(activity, timing.idleSeconds) : activity)
    }

    static func nextExpiry(_ pages: [RememberedPage], cadence: Cadence, now: Date) -> Date? {
        let recent = freshness(cadence)
        return pages.lazy.filter(\.live).map { page in
            let check = page.time + recent
            let deadline = page.time + RememberedPage.livePrivacyLimit
            return check > now ? min(check, deadline) : deadline
        }.min()
    }

    struct View: Hashable, Sendable {
        let window: Int
        let content: Int

        init(_ frame: Snapshot) {
            var identity = Hasher()
            identity.combine(frame.monitor.id)
            identity.combine(frame.focus.bundle)
            identity.combine(frame.focus.process)
            identity.combine(frame.focus.launched)
            identity.combine(frame.focus.window)
            window = identity.finalize()
            var pixels = Hasher()
            pixels.combine(frame.browserTitleID)
            if let sample = frame.sample {
                pixels.combine(sample.width)
                pixels.combine(sample.height)
                sample.pixels.withUnsafeBytes { pixels.combine(bytes: $0) }
            } else {
                for word in frame.words.prefix(160) { pixels.combine(word) }
            }
            content = pixels.finalize()
        }
    }

    static func distinct(_ frame: Snapshot, from previous: Snapshot?) -> Bool {
        guard let previous else { return true }
        guard frame.taken >= previous.taken else { return false }
        if frame.significantlyDiffers(from: previous) { return true }
        if let title = frame.browserTitleID, let prior = previous.browserTitleID, title != prior { return true }
        // Preserve a small value change even on a large, otherwise unchanged table.
        // A different OCR pass on identical pixels alone does not create a page.
        guard !frame.words.isEmpty, !previous.words.isEmpty, frame.sample != previous.sample else { return false }
        return !frame.words.prefix(160).elementsEqual(previous.words.prefix(160)) { $0.text == $1.text }
    }

    /// Prefer an already encoded preview. Under pressure a passive image
    /// gets the average remaining share. Explicit observations keep more detail.
    static func allowance(_ pages: [RememberedPage], live: Bool, explicit: Bool) -> Int {
        let used = pages.reduce(0) { $0 + $1.bytes }
        let ceiling = capacity(live: live)
        let share = max(previewReserve, (memoryLimit - used) / max(1, ceiling - pages.count))
        return min(thumbnailLimit, explicit ? share * 2 : share)
    }

    static func thumbnail(_ image: CGImage, limit: Int) -> Data? {
        guard !Task.isCancelled, limit > 0,
              let initial = try? image.jpeg(maxSide: 1152, quality: 0.68) else { return nil }
        if initial.count <= limit { return initial }
        // One bounded retry using measured compressed bytes per pixel.
        let side = min(1152, max(image.width, image.height))
        let scale = sqrt(Double(limit) / Double(initial.count))
        guard !Task.isCancelled else { return nil }
        if let reduced = try? image.jpeg(maxSide: max(1, Int(Double(side) * scale)), quality: 0.62),
           reduced.count <= thumbnailLimit, reduced.count < initial.count { return reduced }
        return initial.count <= thumbnailLimit ? initial : nil
    }

    /// Build priority groups in linear time, then restore chronological order.
    /// Repeated snapshots of one window/step cannot evict the first and most
    /// recent observation of another task merely by arriving more often.
    private static func ranked(_ pages: [RememberedPage], protecting: Set<Int>, task: UUID?) -> [RememberedPage] {
        var groups = Array(repeating: [RememberedPage](), count: 8)
        var tasks = Set<UUID?>(), windows = Set<Int>(), views = Set<View>()
        let first = pages.first { $0.task == task }?.id
        var steps = Set<Int>()
        for page in pages.reversed() {
            let latestTask = tasks.insert(page.task).inserted
            let latestWindow = windows.insert(page.view.window).inserted
            let unique = views.insert(page.view).inserted
            let milestone = page.task == task && page.step.map { steps.insert($0).inserted } == true
            let rank: Int
            if protecting.contains(page.id) { rank = 0 }
            else if page.id == pages.last?.id || page.id == first { rank = 1 }
            else if latestTask { rank = 2 }
            else if !unique { rank = 7 }
            else if latestWindow { rank = 3 }
            else if milestone { rank = 4 }
            else if page.task == task { rank = 5 }
            else { rank = 6 }
            groups[rank].append(page)
        }
        return groups.flatMap { $0 }
    }

    static func retain(_ pages: [RememberedPage], live: Bool, task: UUID?, protecting: Set<Int>,
                       now: Date = Date(), cadence: Cadence = Cadence()) -> [RememberedPage] {
        let permitted = pages.filter {
            (!live && !$0.live) || $0.isCurrent(on: $0.monitorID, since: .distantPast, now: now)
        }
        let recent = freshness(cadence)
        // Keep the task's original reference and the latest frame of each
        // parked task. Old background samples cannot displace those anchors.
        let start = permitted.first { $0.task == task }?.id
        var latest = Set<UUID?>()
        let valid = Array(permitted.reversed().filter { page in
            if latest.insert(page.task).inserted || page.id == start || protecting.contains(page.id) { return true }
            guard live || page.live else { return true }
            let age = now.timeIntervalSince(page.time)
            if page.task != task { return age < recent }
            if page.step != nil { return true }
            return age < recent
        }.reversed())
        let taskCount = Set(valid.map(\.task)).count
        let windowCount = Set(valid.map(\.view.window)).count
        let visualCount = Set(valid.map(\.view)).count
        let milestones = Set(valid.filter { $0.task == task }.compactMap(\.step)).count
        let ceiling = capacity(live: live)
        // Reserve room for a comparison and its new reference, then grow with
        // actual tasks, windows and observed steps, never beyond the old caps.
        let slots = min(ceiling, max(protecting.count + 1,
            comparisonWidth + 2 * taskCount + windowCount + milestones + visualCount / 2))
        let active = valid.filter { $0.task == task }
        let measured = active.reduce(0) { $0 + $1.bytes } / max(1, active.count)
        let protected = valid.filter { protecting.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        var left = min(memoryLimit, max(protected + thumbnailLimit,
            slots * min(thumbnailLimit, max(previewReserve, measured))))
        var chosen = Set<Int>()
        for page in ranked(valid, protecting: protecting, task: task) {
            if chosen.count >= slots { break }
            guard page.bytes <= left else { continue }
            chosen.insert(page.id)
            left -= page.bytes
        }
        return valid.filter { chosen.contains($0.id) }
    }

    static func index(_ context: PlanningContext) -> [RememberedPage] {
        let keep = Set((context.comparison + context.historyFrames).map(\.id) + [context.recalled?.id].compactMap { $0 })
        let ordered = ranked(context.pages, protecting: keep, task: context.trip.id)
        // One reference and one candidate per requested comparison. Charge
        // active visual context before filling the remaining metadata budget.
        let contextBytes = context.feedback.utf8.count + context.trip.goal.utf8.count
            + context.markup.reduce(0) { $0 + $1.pin.caption.utf8.count }
        let room = max(256, 1024 - contextBytes / 4)
        let windows = Set(context.pages.map(\.view.window)).count
        let demand = windows + keep.count + context.trip.steps.count + 2
        let entries = min(comparisonWidth * 2, max(keep.count + 1, demand))
        var selected = Set<Int>(), bytes = 0
        for page in ordered {
            let size = page.app.utf8.count + 32
            guard bytes + size <= room else { continue }
            selected.insert(page.id)
            bytes += size
            if selected.count == entries { break }
        }
        return context.pages.filter { selected.contains($0.id) }
    }

    /// Caller has already enforced account and task permissions. Do not attach
    /// history automatically from another task, another display or the future.
    static func automatic(_ context: PlanningContext, cloud: Bool, now: Date,
                          cadence: Cadence = Cadence()) -> [RememberedPage] {
        let frame = context.scene
        guard context.crop == nil, context.returnView == nil, context.recalled == nil,
              context.comparison.isEmpty, frame.image != nil, !frame.focus.secure,
              !Boundary.restricted(frame.focus.bundle), !context.pages.isEmpty else { return [] }
        let current = View(frame)
        let recentInterval = freshness(cadence)
        var seen: Set<View> = [current]
        var candidates = [RememberedPage]()
        for page in context.pages.reversed() {
            guard page.task == context.trip.id, page.monitorID == frame.monitor.id,
                  page.time >= context.trip.started, page.time < frame.taken, page.time <= now,
                  now.timeIntervalSince(page.time) < (page.live ? RememberedPage.livePrivacyLimit : ConversationHistory.lifetime),
                  !page.live || page.step != nil || now.timeIntervalSince(page.time) < recentInterval,
                  let data = page.thumbnail, !data.isEmpty, data.count <= thumbnailLimit,
                  seen.insert(page.view).inserted else { continue }
            candidates.append(page)
        }
        guard let recent = candidates.first(where: { $0.view.window == current.window }) ?? candidates.first else { return [] }
        guard !cloud, let reference = candidates.last(where: {
            $0.time < recent.time && $0.view.window == recent.view.window &&
                $0.thumbnail != recent.thumbnail && $0.bytes + recent.bytes <= automaticLimit
        }) else { return [recent] }
        return [reference, recent]
    }

    // Preserve every explicitly requested ID, including the user's order.
    // An identical encoded picture needs only one attachment.
    static func attachments(_ pages: [RememberedPage]) -> [(ids: [Int], image: Data)] {
        var result = [(ids: [Int], image: Data)]()
        for page in pages {
            guard let data = page.thumbnail, !data.isEmpty else { continue }
            if let index = result.firstIndex(where: { $0.image == data }) {
                result[index].ids.append(page.id)
            } else {
                result.append(([page.id], data))
            }
        }
        return result
    }

    static func turns(_ pages: [RememberedPage], live: Bool, remaining: Int,
                      cadence: Cadence = Cadence(), now: Date = Date()) -> Int {
        guard live, !pages.isEmpty else { return 1 }
        let frames = attachments(pages)
        let text = pages.reduce(0) { $0 + $1.bytes - ($1.thumbnail?.count ?? 0) }
        let cost = max(1, frames.reduce(text) { $0 + $1.image.count })
        let active = freshness(cadence)
        guard pages.allSatisfy({ now.timeIntervalSince($0.time) < active }) else { return 1 }
        // An initial reading, a cross-check and a summary are the maximum.
        // Larger comparisons spend more of the same context allowance.
        let passes = 1 + min(2, comparisonWidth / max(1, frames.count))
        return max(1, min(passes, remaining, automaticLimit / cost))
    }
}
