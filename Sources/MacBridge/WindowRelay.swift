import AppKit
import SailCore

/// Three separate, nonactivating windows. The navigator can only address
/// these objects. It receives an actual snapshot of the visible content view,
/// an editor rectangle and AppKit focus metadata. No screen permission, model,
/// global input, user document, pasteboard or accessibility access is used.
@MainActor final class RelayWindows: WindowReturning, ShortDraftReading {
    let rehearsal = false
    let split: Bool
    let openBeforeSplit: Bool
    private let nested: Bool
    // Practice windows only. Record time spent in crop checks separately
    // from full-page reads. No pixel data or text enters the receipt.
    private(set) var cropMS = [String: [Int]]()
    private func recordCrop(_ kind: String, since start: Double) {
        let time = ProcessInfo.processInfo.systemUptime - start
        cropMS[kind, default: []].append(Int((time * 1000).rounded()))
    }
    private func splitting(_ page: Int) -> Bool { split && (page == 0 || nested && page == 1) }
    var tasks: [(page: String, title: String, text: String)] {
        [
            (page: "A", title: "行程", text: split ? "周末去公园和朋友一起骑车看日落" : "周末露营"),
            (page: "B", title: "阅读", text: nested ? "周三下午到学校门口领取借阅证" : "读书计划"),
            (page: "C", title: "运动", text: "晨跑公园"),
        ]
    }
    init(split: Bool = false, openBeforeSplit: Bool = false, nested: Bool = false) {
        self.nested = nested && split && !openBeforeSplit
        self.split = split
        self.openBeforeSplit = split && openBeforeSplit
    }
    private(set) var rooms = [TrialWindowSurface]()
    private(set) var visits = [Int]()
    private(set) var raised = [Int]()
    private(set) var current = 0
    private(set) var interrupted = false
    private var room: TrialWindowSurface { rooms[current] }
    var onTouch: (() -> Void)?
    func check() throws {
        try Task.checkCancellation()
        if interrupted { throw CancellationError() }
    }
    func open(_ i: Int) async throws {
        try check()
        guard rooms.count == i, tasks.indices.contains(i) else { throw SailError("练习窗口的打开顺序有误。") }
        let page = tasks[i]
        let window = TrialWindowSurface()
        rooms.append(window)
        current = i
        visits.append(i)
        window.relayText = page.text
        let pad = window.notebook
        let panel = pad.panel
        if let rect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let size = panel.frame.size
            let dy = max(0, min(82, (rect.height - size.height - 24) / 2))
            let dx = max(0, min(27, (rect.width - size.width - 24) / 2))
            panel.setFrameOrigin(
                NSPoint(
                    x: rect.midX - size.width / 2 + CGFloat(i - 1) * dx,
                    y: rect.midY - size.height / 2 + CGFloat(1 - i) * dy))
        }
        panel.hasShadow = true
        panel.isMovable = false
        panel.title = "声帆练习 " + page.page
        panel.touched = { [weak self] in
            self?.interrupted = true
            self?.onTouch?()
        }
        pad.headline.stringValue = "\(page.page)     \(page.title)    ·    三窗接力"
        pad.headline.textColor = NSColor(calibratedRed: 0.02, green: 0.34, blue: 0.32, alpha: 1)
        pad.headline.frame.size.width = 335
        let label = NSTextField(labelWithString: "点任一练习窗口即可停止")
        label.alignment = .right
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.frame = CGRect(x: 370, y: 279, width: 235, height: 26)
        panel.contentView?.addSubview(label)
        pad.status.stringValue = "即将写入本页草稿"
        try await window.open(viewOnly: true)
        try check()
        if splitting(i) && !openBeforeSplit {
            // This sheet opens for immediate entry. No program action is
            // needed to activate it, and no artificial prefix is prefilled.
            pad.field.isEditable = true
            guard pad.field.string.isEmpty, panel.makeFirstResponder(pad.field) else {
                throw SailError("原生文本框未就绪。")
            }
            pad.status.stringValue = nested ? "写到一半时会定时换任务" : "将在第 5 和第 10 个字后换任务"
            panel.displayIfNeeded()
        }
        let ids = rooms.map { $0.panel.windowNumber }
        guard Set(ids).count == rooms.count, ids.allSatisfy({ $0 > 0 }) else { throw SailError("无法区分三个练习窗口。") }
    }
    func closeAll() {
        onTouch = nil
        for pair in rooms {
            pair.notebook.panel.touched = nil
            pair.keyReceipt = nil
            pair.releaseInputs()
            pair.panel.orderOut(nil)
            pair.panel.close()
        }
    }
    func returnToWindow(_ saved: Focus) async throws {
        try check()
        guard saved.process == ProcessInfo.processInfo.processIdentifier,
            saved.bundle == "net.voxsail.windowcheck",
            let i = rooms.firstIndex(where: { $0.panel.windowNumber == Int(saved.window) && $0.panel.isVisible })
        else { throw SailError("原来的练习窗口已关闭。") }
        current = i
        room.panel.orderFrontRegardless()
        room.panel.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        try check()
        guard current == i, room.panel.windowNumber == Int(saved.window), room.panel.isVisible
        else { throw SailError("切换被打断，已停止。") }
        raised.append(i)
        visits.append(i)
    }
    func prepare() async throws {
        try check()
        try await room.prepare()
    }
    func awaitNeutralInput() async throws {
        try check()
        try await room.awaitNeutralInput()
    }
    func releaseInputs() {
        if rooms.indices.contains(current) { room.releaseInputs() }
    }
    func insertionAtEnd(ofUTF16 count: Int, in focus: Focus) -> Bool {
        let field = room.notebook.field
        return room.panel.windowNumber == Int(focus.window) && room.panel.firstResponder === field
            && field.isEditable && field.textStorage?.length == count
            && field.selectedRange() == NSRange(location: count, length: 0)
    }
    func seesDifferentPrint(in scene: Snapshot, reported: WordBox) async throws -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordCrop("veto", since: start) }
        return try await TextVision.printConflict(scene, reported: reported)
    }
    func prepareForShortDraft() { TextVision.prepareForShortDraft() }
    func readShortDraft(in scene: Snapshot, units: Int) async throws -> [WordBox] {
        try check()
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordCrop("short", since: start) }
        return try await TextVision.inspectEditor(in: scene, verifiedUTF16: units, brief: true)
    }
    func rereadDecoratedEditor(in scene: Snapshot, verifiedUTF16 length: Int) async throws -> [WordBox] {
        try check()
        return try await TextVision.inspectEditor(in: scene, verifiedUTF16: length, trailingSymbol: true)
    }
    func rereadEditor(in scene: Snapshot, verifiedUTF16 length: Int) async throws -> [WordBox] {
        try check()
        let start = ProcessInfo.processInfo.systemUptime
        defer { recordCrop("regular", since: start) }
        return try await TextVision.inspectEditor(in: scene, verifiedUTF16: length)
    }
    func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
        try check()
        let initial = room
        let scene = try await initial.observe(need, displayID: displayID)
        try check()
        guard room === initial, room.panel.isVisible else { throw SailError("练习窗口已改变。") }
        var focus = scene.focus
        let field = initial.notebook.field
        let rect = field.convert(field.bounds, to: nil)
        focus.textFocus = focus.field != nil && field.isEditable
        focus.editorArea = .bounds(
            CGRect(
                x: rect.minX, y: room.panel.frame.height - rect.maxY,
                width: rect.width, height: rect.height))
        return Snapshot(
            monitor: scene.monitor, monitors: scene.monitors, focus: focus,
            image: scene.image, sample: scene.sample, words: scene.words, mouse: scene.mouse, taken: scene.taken)
    }
    func refine(_ term: String, in scene: Snapshot) async throws -> [WordBox] {
        try check()
        return try await room.refine(term, in: scene)
    }
    func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws {
        try check()
        guard room.panel.windowNumber == Int(verified.focus.window), room.panel.isVisible else {
            throw SailError("练习输入目标已过期。")
        }
        if splitting(current) {
            let expected = tasks[current].text
            let draft = room.notebook.field.string
            guard room.notebook.submitCount == 0, draft.count == room.keys else {
                throw SailError("练习不允许重复保存或覆盖手工改稿。")
            }
            switch (room.delivered - (openBeforeSplit ? 1 : 0), item.action) {
            case (-1, .click(_, .single)) where item.target == "开始编辑" && draft.isEmpty: break
            case (0, .text(let remaining)) where draft + remaining == expected:
                room.relayText = remaining
            case (1, .click(_, .single)) where item.target == "完成记录" && draft == expected: break
            default: throw SailError("练习制止了重复补写或额外点击。")
            }
        } else {
            switch (room.delivered, item.action) {
            case (0, .click(_, .single)) where item.target == "开始编辑": break
            case (1, .text(let word)) where word == tasks[current].text: break
            case (2, .click(_, .single)) where item.target == "完成记录": break
            default: throw SailError("练习拒绝了额外动作，未向其他窗口发送输入。")
            }
        }
        try await room.perform(item, verified: verified, progress: progress)
        try check()
    }
}

extension WindowTrial {
    public typealias Route = TrialReceipt.RelayRoute

    /// Preview a complete live handoff with the same Navigator used by the
    /// real app. Only the three fixture actions can be approved automatically.
    @MainActor public static func relay(
        route: Route = .first, showSteps: Bool = true,
        progress: @escaping (String) -> Void = { _ in }
    ) async throws -> TrialReceipt {
        let start = Date()
        if route.twoUnfinishedFields {
            let sample = try await timedTrial(
                a: 16, b: 14, reverse: route == .twoDraftsReverse, showSteps: showSteps, progress: progress)
            guard sample.stops.count == 2, sample.clicks == 4, sample.characters == [15,14,4],
                sample.submitted == [1,1,1], sample.misses == 0, sample.approvals == 9 else {
                throw SailError("两份补写记录无法核对。")
            }
            var receipt = TrialReceipt(.relay, start: start, ok: true)
            receipt.relayRoute = route
            receipt.frames = sample.frames
            receipt.reads = sample.vision
            receipt.clicks = sample.clicks
            receipt.characters = sample.characters.reduce(0, +)
            receipt.guardChecks = sample.approvals
            receipt.interruptedCounts = sample.stops
            let path = sample.path.map { ["A","B","C"][$0] }.joined(separator: " → ")
            let summary = "\(path) · 分别在第 \(sample.stops[0]) 和第 \(sample.stops[1]) 字停下 · 33 字，各保存一次。"
            progress(summary)
            print("✓ " + summary)
            return receipt
        }
        let watch = ContinuousClock.now
        let desk = RelayWindows()
        let nav = Navigator(surface: desk)
        desk.onTouch = { [weak nav] in nav?.stop() }
        defer {
            nav.stop()
            nav.forgetSession()
            desk.closeAll()
        }
        var proofs = 0
        var turns = 0
        var abandoned = [UUID]()
        let policy = NavigationPolicy(
            mode: .review, pace: .brisk, steps: 6, requests: 2, preferPlanner: false, keepPictures: false)
        func step(_ text: String) {
            print("练习 \(String(describing: route))  \(text)")
            progress(text)
        }
        func run(_ text: String, at i: Int, untilSave: Bool = false, refusal: Bool = false) async throws {
            try desk.check()
            turns += 1
            nav.start(text, policy: policy)
            // An earlier confirmation is never reusable, even for this same
            // card. Attempt to reuse its opaque ticket while the new one waits.
            while nav.phase.active {
                try desk.check()
                guard watch.duration(to: .now) < .seconds(60) else {
                    throw SailError("接力实测超过时限。")
                }
                guard nav.phase != .question, nav.phase != .paused else { throw SailError("接力实测暂停。" + nav.status) }
                if nav.phase == .approval, let check = nav.checkpoint {
                    guard !refusal, desk.current == i else { throw SailError("切回的窗口与预期不一致。") }
                    let room = desk.rooms[i]
                    let stepNumber = room.delivered
                    switch (stepNumber, check.item.action) {
                    case (0, .click(_, .single)) where check.item.target == "开始编辑": break
                    case (1, .text(let phrase)) where phrase == desk.tasks[i].text: break
                    case (2, .click(_, .single)) where check.item.target == "完成记录":
                        if untilSave {
                            guard room.notebook.field.string == desk.tasks[i].text, room.notebook.accepted.isEmpty
                            else {
                                throw SailError("切换前的练习草稿不正确。")
                            }
                            abandoned.append(check.id)
                            guard nav.parkForReplacement(), nav.checkpoint == nil,
                                nav.parked.count == i + 1
                            else { throw SailError("未保留原练习的中断点。") }
                            room.notebook.status.stringValue = "已暂存，尚未完成"
                            room.panel.displayIfNeeded()
                            return
                        }
                    default: throw SailError("练习方案超出当前步骤。")
                    }
                    for old in abandoned {
                        nav.accept(id: old)
                        guard nav.checkpoint?.id == check.id, room.delivered == stepNumber else {
                            throw SailError("已失效的确认不能代替当前确认。")
                        }
                    }
                    if showSteps { try await Task.sleep(for: .milliseconds(210)) }
                    try desk.check()
                    guard nav.phase == .approval, nav.checkpoint?.id == check.id else { throw SailError("练习确认已过期。") }
                    nav.accept(id: check.id)
                    proofs += 1
                }
                try await Task.sleep(for: .milliseconds(18))
            }
            try desk.check()
            if refusal {
                guard nav.phase == .failed, desk.rooms[i].delivered == 2,
                    nav.parked.contains(where: { $0.number == i + 1 })
                else {
                    throw SailError("变更或关闭的原稿没有留在核对状态。")
                }
                return
            }
            guard nav.phase == .finished, desk.current == i, !untilSave,
                desk.rooms[i].notebook.accepted == [desk.tasks[i].text]
            else {
                throw SailError("练习 \(desk.tasks[i].page) 未完成。" + nav.status)
            }
        }
        for i in desk.tasks.indices {
            let row = desk.tasks[i]
            step("打开 \(row.page) · \(row.title)，" + (i == 2 ? "先完成这一页。" : "写完草稿后切走。"))
            try await desk.open(i)
            try await run("点击「开始编辑」，输入「\(row.text)」，点击「完成记录」", at: i, untilSave: i < 2)
            if showSteps { try await Task.sleep(for: .milliseconds(330)) }
        }
        guard nav.parked.count == 2, abandoned.count == 2 else { throw SailError("需要保留两份独立草稿。") }
        let a = desk.rooms[0].notebook
        let skip = route == .changed || route == .closed
        switch route {
        case .changed: a.field.string = "人工改稿"
        case .closed: a.panel.close()
        case .renamed:
            guard let row = nav.parked.first(where: { $0.number == 1 }) else { throw SailError("找不到第一项练习。") }
            try nav.nameTask(row.id, "周末行程")
        case .first, .reverse: break
        case .twoDrafts, .twoDraftsReverse: throw SailError("双稿接力已在独立练习完成。")
        }
        // No remembered point is valid after this deliberate layout change.
        if route != .closed { a.changeLayout() }
        let order = route == .reverse ? [1, 0] : [0, 1]
        for p in order {
            let cue = p == 1 ? "返回第二个任务" : route == .renamed ? "返回名为周末行程的任务" : "回到最初的任务"
            step("\(cue) · \(desk.tasks[p].page)，检查原稿和新的按钮位置。")
            try await run(cue, at: p, refusal: p == 0 && skip)
            if showSteps { try await Task.sleep(for: .milliseconds(450)) }
        }
        try desk.check()
        let expected = route == .closed ? [1] : order
        guard turns == 5, desk.raised == expected, desk.visits == [0, 1, 2] + expected,
            nav.parked.count == (skip ? 1 : 0), proofs == (skip ? 8 : 9)
        else { throw SailError("窗口接力顺序或重新确认次数不正确。") }
        for (i, room) in desk.rooms.enumerated() {
            let keep = i == 0 && skip
            let text = desk.tasks[i].text
            let wanted = keep && route == .changed ? "人工改稿" : text
            guard room.notebook.beginCount == 1, room.notebook.submitCount == (keep ? 0 : 1),
                room.notebook.accepted == (keep ? [] : [text]), room.notebook.field.string == wanted,
                room.keys == text.count, room.hits == (keep ? 1 : 2), room.delivered == (keep ? 2 : 3),
                room.notebook.mistakes == 0, room.readCount >= 2
            else { throw SailError("练习窗口出现漏写、重复输入或保存不一致。") }
        }
        var receipt = TrialReceipt(.relay, start: start, ok: true)
        receipt.relayRoute = route
        receipt.frames = desk.rooms.reduce(0) { $0 + $1.captureDurations.count }
        receipt.reads = desk.rooms.reduce(0) { $0 + $1.readCount }
        receipt.clicks = desk.rooms.reduce(0) { $0 + $1.hits }
        receipt.characters = desk.rooms.reduce(0) { $0 + $1.keys }
        receipt.guardChecks = proofs
        let path = desk.visits.map { desk.tasks[$0].page }.joined(separator: " → ")
        step("\(path)   \(receipt.durationMS) ms   输入 \(receipt.characters) 字   点击 \(receipt.clicks) 次   全局输入 0")
        return receipt
    }
}
