import AppKit
import SailCore

extension WindowTrial {
    public enum SplitChange { case none, selectionOnReturn, selectionAfterPreview }
    /// A real delivery cut in the middle of a literal, twice. No injected
    /// input on the user's desktop. The navigator sees the initial phrase
    /// exactly once and only a reference to the original task on each return.
    @MainActor public static func splitRelay(
        showSteps: Bool = true, change: SplitChange = .none,
        progress: @escaping (String) -> Void = { _ in }
    ) async throws -> TrialReceipt {
        var turn = 0
        let selectOnReturn = change == .selectionOnReturn
        let retry = change == .selectionAfterPreview
        let start = Date()
        let began = ContinuousClock.now
        let desk = RelayWindows(split: true)
        let nav = Navigator(surface: desk)
        let policy = NavigationPolicy(
            mode: .review, pace: .brisk, steps: 7, requests: 2, preferPlanner: false, keepPictures: false)
        desk.onTouch = { [weak nav] in nav?.stop() }
        defer {
            nav.stop()
            nav.forgetSession()
            desk.closeAll()
        }
        let original = desk.tasks[0].text
        var approved = [UUID]()
        var receipts = [String]()
        var splits = [Int]()
        var interruptedTicket: UUID?
        func say(_ text: String) {
            progress(text)
            print("练习 split  \(text)")
        }
        func next(
            _ words: String, page i: Int, cut: Int? = nil, refuse: Bool = false, changeAfterApproval: Bool = false
        ) async throws {
            try desk.check()
            let sheet = desk.rooms[i]
            turn += 1
            nav.start(words, policy: policy)
            while nav.phase.active {
                try desk.check()
                guard began.duration(to: .now) < .seconds(75) else { throw SailError("半句接力超过时限。") }
                if nav.phase == .paused {
                    guard let cut, i == 0, splits.last == cut, sheet.keys == cut,
                        sheet.notebook.field.string == String(original.prefix(cut)),
                        sheet.notebook.accepted.isEmpty, nav.parkForReplacement(),
                        nav.parked.count == 1, let row = nav.parked.first, row.state == .unfinishedText,
                        row.number == 1, interruptedTicket == nil || interruptedTicket == row.id
                    else { throw SailError("未能在已送达的文字处暂存，已停止。") }
                    interruptedTicket = row.id
                    let note = "A 已收到 \(cut) 个字，先去处理 \(cut == 5 ? "B" : "C")。"
                    say(note)
                    sheet.notebook.status.stringValue = note
                    sheet.panel.displayIfNeeded()
                    if showSteps { try await Task.sleep(for: .milliseconds(720)) }
                    return
                }
                guard nav.phase != .question else { throw SailError("练习需要人工核对。") }
                if nav.phase == .approval, let check = nav.checkpoint {
                    guard !refuse, desk.current == i, !approved.contains(check.id) else {
                        throw SailError("不应出现这一步确认。")
                    }
                    switch (i, sheet.delivered, check.item.action) {
                    case (0, -1, .click(_, .single)) where check.item.target == "开始编辑" && sheet.keys == 0: break
                    case (0, 0, .text(let suffix))
                    where sheet.notebook.field.string + suffix == original:
                        guard !suffix.isEmpty else { throw SailError("没有需要补写的文字。") }
                    case (0, 1, .click(_, .single))
                    where check.item.target == "完成记录" && sheet.notebook.field.string == original:
                        guard splits == [5, 10] else { throw SailError("未完成两次换窗，不能保存。") }
                        say("A 全文已核对，单独确认新的按钮位置。")
                    case (1...2, 0, .click(_, .single)) where check.item.target == "开始编辑": break
                    case (1...2, 1, .text(let value)) where value == desk.tasks[i].text: break
                    case (1...2, 2, .click(_, .single)) where check.item.target == "完成记录": break
                    default: throw SailError("练习方案出现额外输入。")
                    }
                    // Deliberately try a stale approval from a different stage.
                    if let stale = approved.last {
                        nav.accept(id: stale)
                        guard nav.checkpoint?.id == check.id else { throw SailError("旧确认改变了新步骤。") }
                    }
                    if showSteps { try await Task.sleep(for: .milliseconds(230)) }
                    try desk.check()
                    guard nav.checkpoint?.id == check.id else { throw SailError("确认已经过期。") }
                    if changeAfterApproval {
                        guard i == 0, sheet.keys == 10, approved.count == 8, nav.parked.isEmpty
                        else { throw SailError("预览时任务状态不符。") }
                        sheet.notebook.field.setSelectedRange(NSRange(location: 2, length: 4))
                        say("预览后改变选区，再确认旧预览。")
                    }
                    approved.append(check.id)
                    nav.accept(id: check.id)
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            try desk.check()
            if refuse || changeAfterApproval {
                guard nav.phase == .failed, sheet.keys == 10, sheet.notebook.accepted.isEmpty,
                    nav.parked.count == 1, nav.parked.first?.id == interruptedTicket
                else { throw SailError("选区变化后没有保留待核对的草稿。") }
            } else {
                guard nav.phase == .finished, cut == nil, desk.current == i,
                    sheet.notebook.accepted == [desk.tasks[i].text]
                else { throw SailError("练习 \(desk.tasks[i].page) 尚未完成。" + nav.status) }
            }
        }

        try await desk.open(0)
        let a = desk.rooms[0]
        a.keyReceipt = { [weak nav] value in
            receipts.append(value)
            if value.count == 5 || value.count == 10 {
                splits.append(value.count)
                nav?.pause()
            }
        }
        say("先在 A 写下行程，写到一半会收到两件新任务。")
        let initial = "输入「\(original)」，然后点击「完成记录」"
        try await next(initial, page: 0, cut: 5)
        for i in 1...2 {
            let job = desk.tasks[i]
            try await desk.open(i)
            say("完成 \(job.page) 的\(job.title)记录。")
            try await next("点击「开始编辑」，输入「\(job.text)」，点击「完成记录」", page: i)
            if showSteps { try await Task.sleep(for: .milliseconds(410)) }
            if i == 2 {
                a.notebook.changeLayout()
                if selectOnReturn { a.notebook.field.setSelectedRange(NSRange(location: 2, length: 4)) }
            }
            let back = i == 1 ? "回到最初的任务" : "继续一开始的任务"
            say("\(back)，检查 A 的原文、光标和当前按钮。")
            if retry && i == 2 {
                try await next(back, page: 0, changeAfterApproval: true)
                guard approved.count == 9, a.notebook.field.string == String(original.prefix(10)),
                    let row = nav.parked.first, row.number == 1, row.state == .unfinishedText
                else { throw SailError("核对失败后暂存内容或确认次数不符。") }
                say("A 仍在暂存区，练习器将光标放回末尾并重新请求。")
                a.notebook.field.setSelectedRange(NSRange(location: a.notebook.field.string.utf16.count, length: 0))
            }
            try await next(back, page: 0, cut: i == 1 ? 10 : nil, refuse: selectOnReturn && i == 2)
        }
        try desk.check()
        let length = selectOnReturn ? 10 : original.count
        let path = retry ? [0, 1, 0, 2, 0, 0] : [0, 1, 0, 2, 0]
        guard desk.visits == path, desk.raised == Array(repeating: 0, count: retry ? 3 : 2), splits == [5, 10],
            receipts == (1...length).map({ String(original.prefix($0)) }), a.keys == length,
            a.notebook.field.string == String(original.prefix(length)),
            a.notebook.submitCount == (selectOnReturn ? 0 : 1),
            a.hits == (selectOnReturn ? 0 : 1), a.delivered == (selectOnReturn ? 0 : 2),
            a.notebook.beginCount == 0, turn == (retry ? 6 : 5),
            approved.count == (selectOnReturn ? 8 : retry ? 11 : 10),
            nav.parked.count == (selectOnReturn ? 1 : 0),
            desk.rooms.allSatisfy({ $0.notebook.mistakes == 0 && $0.readCount > 0 })
        else { throw SailError("窗口顺序、逐字内容或确认次数不符。") }
        for i in 1...2 {
            let room = desk.rooms[i]
            guard room.notebook.accepted == [desk.tasks[i].text], room.keys == desk.tasks[i].text.count,
                room.notebook.field.string == desk.tasks[i].text, room.hits == 2, room.delivered == 3
            else { throw SailError("临时插入的任务出现重复或遗漏。") }
        }
        var receipt = TrialReceipt(.split, start: start, ok: true)
        receipt.frames = desk.rooms.map(\.captureDurations.count).reduce(0, +)
        receipt.reads = desk.rooms.map(\.readCount).reduce(0, +)
        receipt.clicks = desk.rooms.map(\.hits).reduce(0, +)
        receipt.characters = desk.rooms.map(\.keys).reduce(0, +)
        receipt.guardChecks = approved.count
        let result = selectOnReturn ? "已有选区，A 停在第 10 个字" : "A 写满 15 字，三个窗口各保存一次"
        let route = desk.visits.map { desk.tasks[$0].page }.joined(separator: " → ")
        say("\(route)   \(result)   \(receipt.durationMS) ms   全局输入 0")
        return receipt
    }
}
