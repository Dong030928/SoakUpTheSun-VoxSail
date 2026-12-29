import AppKit
import SailCore

extension WindowTrial {
    /// Two real editors remain half full while a third receives its own
    /// request. All data and all operations are limited to RelayWindows.
    package struct TimedHandoff: Encodable {
        var delayMS: [Int]
        var elapsedUS = [Int]()
        var stops = [Int]()
        var returns = [Int]()
        var path = [Int]()
        var approvals = 0
        var characters = [Int]()
        var submitted = [Int]()
        var misses = 0
        var vision = 0
        var clicks = 0
        var frames = 0
        var captureMS = [[Int]]()
        var pageReadMS = [[Int]]()
        var keyAndClickMS = [[Int]]()
        var cropMS = [String: [Int]]()
        var stageEndsMS = [Int]()
        var durationMS = 0
    }

    @MainActor package static func timedTrial(
        a: Int, b: Int, reverse: Bool, showSteps: Bool = false,
        progress: @escaping (String) -> Void = { _ in }
    ) async throws -> TimedHandoff {
        guard (0...24).contains(a), (0...24).contains(b) else { throw SailError("无效的接力时序。") }
        let desk = RelayWindows(split: true, nested: true)
        let nav = Navigator(surface: desk)
        let start = ContinuousClock.now
        let policy = NavigationPolicy(
            mode: .review, pace: .brisk, steps: 6, requests: 2, preferPlanner: false, keepPictures: false)
        var record = TimedHandoff(delayMS: [a, b])
        var trace = [[String](), [String]()]
        var triggers: [Task<Void, Never>] = []
        var approved = [UUID]()
        var held = [UUID]()
        desk.onTouch = { [weak nav] in nav?.stop() }
        defer {
            for trigger in triggers { trigger.cancel() }
            nav.stop()
            nav.forgetSession()
            desk.closeAll()
        }

        func arm(_ i: Int) {
            let room = desk.rooms[i]
            let wait = record.delayMS[i]
            let anchor = 1
            var firstReceipt: ContinuousClock.Instant?
            room.keyReceipt = { [weak nav, weak room] value in
                trace[i].append(value)
                if trace[i].count == 1 { firstReceipt = .now }
                guard trace[i].count == anchor, let first = firstReceipt else { return }
                if wait == 0 {
                    // Interrupt synchronously only after delivery, never
                    // from a guessed offset in the intended text.
                    guard let nav, let room, room.keys == anchor, nav.inserted == anchor,
                        nav.phase == .performing, nav.interruptForSpeech(explicit: false) else { return }
                    let elapsed = first.duration(to: .now).components
                    record.elapsedUS.append(Int(elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000))
                    record.stops.append(room.keys)
                    return
                }
                let clock = Task { @MainActor [weak nav, weak room] in
                    do {
                        try await Task.sleep(
                            until: first + .milliseconds(wait), tolerance: .microseconds(200), clock: .continuous)
                    } catch { return }
                    guard let nav, let room, !Task.isCancelled, record.stops.count == i,
                        nav.phase == .performing, nav.interruptForSpeech()
                    else { return }
                    let took = first.duration(to: .now).components
                    record.elapsedUS.append(Int(took.seconds * 1_000_000 + took.attoseconds / 1_000_000_000_000))
                    record.stops.append(room.keys)
                }
                triggers.append(clock)
            }
        }

        func run(_ phrase: String, page: Int, split: Bool = false) async throws {
            defer {
                let time = start.duration(to: .now).components
                record.stageEndsMS.append(Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000))
            }
            let slot = desk.rooms[page]
            let task = desk.tasks[page]
            if showSteps {
                if split { progress("开始写 \(task.page) · \(task.title)，送达第一字后开始计时。") }
                else if page == 2 { progress("A、B 都还没写完，现在先完成 C。") }
                else { progress("返回 \(task.page)，重新核对原稿和光标，只补余下的字。") }
                try await Task.sleep(for: .milliseconds(370))
                try desk.check()
            }
            nav.start(phrase, policy: policy)
            while nav.phase.active {
                try desk.check()
                guard nav.phase != .question else {
                    throw SailError("任务 \(task.page) 要求人工判断，练习已停在第 \(desk.visits.count) 段。")
                }
                guard start.duration(to: .now) < .seconds(70) else {
                    let pageTime = desk.rooms.flatMap(\.recognitionDurations).reduce(0,+)
                    let cropTime = desk.cropMS.values.flatMap { $0 }.reduce(0,+)
                    throw SailError(
                        "接力超时。第 \(desk.visits.count) 段 \(task.page)，已完成 \(approved.count) 次确认。整页识字 \(pageTime) 毫秒，局部核对 \(cropTime) 毫秒。")
                }
                if nav.phase == .paused {
                    guard split, page < 2, desk.current == page, record.stops.count == page + 1,
                        let n = record.stops.last, (1..<task.text.count).contains(n),
                        slot.keys == n, slot.notebook.field.string == String(task.text.prefix(n)),
                        slot.notebook.accepted.isEmpty
                    else { throw SailError("任务 \(task.page) 的打断偏离了原稿。已送达 \(slot.keys)，暂停 \(record.stops)。") }
                    guard nav.parkForReplacement(),
                        let card = nav.parked.first(where: { $0.number == page + 1 }),
                        card.state == .unfinishedText, !held.contains(card.id), nav.parked.count == page + 1
                    else { throw SailError("任务 \(task.page) 的时间打断没有停在原稿中间。已送达 \(slot.keys)，暂停 \(record.stops)。") }
                    if showSteps {
                        slot.notebook.status.stringValue = "已暂停，暂存这一段"
                        slot.panel.displayIfNeeded()
                    }
                    held.append(card.id)
                    progress("\(task.page) 在实际收到 \(n) 个字后暂停。")
                    return
                }
                if nav.phase == .approval, let check = nav.checkpoint {
                    guard desk.current == page, !approved.contains(check.id) else { throw SailError("确认失效。") }
                    switch (page, slot.delivered, check.item.action) {
                    case (0...1, 0, .text(let suffix))
                    where !suffix.isEmpty && slot.notebook.field.string + suffix == task.text:
                        guard split ? slot.keys == 0 : slot.keys == record.stops[page] else {
                            throw SailError("补写起点与实际送达的字数不符。")
                        }
                    case (0...1, 1, .click(_, .single))
                    where !split && check.item.target == "完成记录" && slot.notebook.field.string == task.text: break
                    case (2, 0, .click(_, .single)) where check.item.target == "开始编辑": break
                    case (2, 1, .text(let full)) where full == task.text: break
                    case (2, 2, .click(_, .single)) where check.item.target == "完成记录": break
                    default: throw SailError("练习请求超出了本页允许的动作。")
                    }
                    for old in approved {
                        nav.accept(id: old)
                        guard nav.checkpoint?.id == check.id else { throw SailError("前一页的确认被复用。") }
                    }
                    if showSteps {
                        try await Task.sleep(for: .milliseconds(260))
                        try desk.check()
                        guard nav.phase == .approval, nav.checkpoint?.id == check.id else {
                            throw SailError("练习确认不再有效。")
                        }
                    }
                    approved.append(check.id)
                    nav.accept(id: check.id)
                }
                try await Task.sleep(for: .milliseconds(12))
            }
            try desk.check()
            guard !split, nav.phase == .finished, desk.current == page, slot.notebook.accepted == [task.text] else {
                throw SailError("\(task.page) 练习没有完成。断点 \(record.stops)。" + nav.status + " 本页识别 \(slot.lastWords)")
            }
        }

        for i in 0...2 {
            try await desk.open(i)
            let suffix = "输入「\(desk.tasks[i].text)」，然后点击「完成记录」"
            if i < 2 {
                arm(i)
                try await run(suffix, page: i, split: true)
                if showSteps {
                    try await Task.sleep(for: .milliseconds(750))
                    try desk.check()
                }
            } else {
                try await run("点击「开始编辑」，" + suffix, page: i)
            }
        }
        guard held.count == 2, Set(held) == Set(nav.parked.map(\.id)) else { throw SailError("两份暂存稿没有保留。") }
        desk.rooms[0].notebook.changeLayout()
        let back = reverse ? [1, 0] : [0, 1]
        for i in back {
            let phrase = i == 0 ? "回到最初的任务" : "返回第二个任务"
            progress(phrase)
            guard nav.parked.contains(where: { $0.id == held[i] }) else { throw SailError("没有保留原任务。") }
            try await run(phrase, page: i)
            guard !nav.parked.contains(where: { $0.id == held[i] }) else { throw SailError("原任务已完成却没有移出暂存区。") }
        }
        try desk.check()
        guard desk.raised == back, desk.visits == [0, 1, 2] + back, nav.parked.isEmpty,
            approved.count == 9, triggers.count == record.delayMS.filter({ $0 > 0 }).count,
            record.stops.count == 2, record.elapsedUS.count == 2
        else { throw SailError("找回顺序或确认次数不完整。") }
        for (i, room) in desk.rooms.enumerated() {
            let content = desk.tasks[i].text
            guard room.keys == content.count, room.notebook.accepted == [content],
                room.notebook.field.string == content, room.notebook.submitCount == 1,
                room.hits == (i == 2 ? 2 : 1), room.delivered == (i == 2 ? 3 : 2),
                room.notebook.mistakes == 0, room.readCount > 0,
                i == 2 || trace[i] == (1...content.count).map({ String(content.prefix($0)) })
            else { throw SailError("中途出现了多余、错误或漏掉的输入。") }
        }
        record.returns = desk.raised
        record.path = desk.visits
        record.approvals = approved.count
        record.characters = desk.rooms.map(\.keys)
        record.submitted = desk.rooms.map(\.notebook.submitCount)
        record.misses = desk.rooms.map(\.notebook.mistakes).reduce(0, +)
        record.vision = desk.rooms.map(\.readCount).reduce(0, +)
        record.clicks = desk.rooms.map(\.hits).reduce(0, +)
        record.frames = desk.rooms.map { $0.captureDurations.count }.reduce(0, +)
        record.captureMS = desk.rooms.map(\.captureDurations)
        record.pageReadMS = desk.rooms.map(\.recognitionDurations)
        record.keyAndClickMS = desk.rooms.map(\.actionDurations)
        record.cropMS = desk.cropMS
        let duration = start.duration(to: .now).components
        record.durationMS = Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        return record
    }
}
