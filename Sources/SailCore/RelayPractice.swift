import Combine
import Foundation

/// Three in-memory forms exercise the production navigator. The surface has
/// no handle to AppKit, system input, capture, a microphone, or a planner.
@MainActor public final class RelayPractice: ObservableObject {
    public struct Card: Identifiable, Sendable {
        public let id: Int
        public let letter: String
        public let title: String
        public let symbol: String
        public fileprivate(set) var seed: String
        public fileprivate(set) var draft = ""
        public fileprivate(set) var written = 0
        public fileprivate(set) var saved: [String] = []
        public fileprivate(set) var closed = false
        fileprivate var task: UUID?
        public var started: Bool { task != nil }
        public var changed: Bool { written > 0 && draft != seed }
    }

    nonisolated private static func defaults() -> [Card] {
        [
            Card(id: 0, letter: "A", title: "周末行程", symbol: "tram", seed: "去看海上日出"),
            Card(id: 1, letter: "B", title: "采购清单", symbol: "basket", seed: "牛奶和燕麦"),
            Card(id: 2, letter: "C", title: "阅读笔记", symbol: "book", seed: "再读第三章"),
        ]
    }
    @Published public private(set) var cards = defaults()
    @Published public private(set) var current: Int?
    @Published public private(set) var path: [String] = []
    @Published public private(set) var notice = ""
    public let nav: Navigator
    private let policy = NavigationPolicy(mode: .automatic, pace: .brisk, keepPictures: false)

    public init() {
        let scene = Stage()
        nav = Navigator(surface: scene)
        scene.exercise = self
        nav.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    public var stable: Bool { !nav.phase.active || nav.phase == .approval || nav.phase == .paused }
    public var canApprove: Bool { nav.phase == .approval && nav.checkpoint?.item.target == "保存" }
    public var complete: Bool { cards.allSatisfy { $0.saved == [$0.seed] && $0.written == 1 && !$0.closed } }
    public func parked(_ index: Int) -> ParkedTask? {
        guard cards.indices.contains(index), let id = cards[index].task else { return nil }
        return nav.parked.first { $0.id == id }
    }
    public func chooseText(_ value: String, at index: Int) {
        guard cards.indices.contains(index), !cards[index].started else { return }
        cards[index].seed = String(value.prefix(48))
    }
    public func begin(_ index: Int) {
        guard stable, cards.indices.contains(index), !cards[index].started else { return }
        let value = cards[index].seed.trimmed
        let goal = "输入「" + value + "」，点击「保存」"
        let expected: [Instruction] = [.doAction(.text(value)), .locate("保存", .click(.single, []))]
        guard !value.isEmpty, !value.contains(where: { $0.isNewline || $0 == "\t" }),
            (try? Commands.parse(goal)) == expected
        else {
            notice = "请填一行简短文字，不含用来结束指令的引号。"
            return
        }
        guard !nav.phase.active || nav.parkForReplacement() else {
            notice = nav.status
            return
        }
        notice = ""
        cards[index].seed = value
        show(index)
        nav.start(goal, policy: policy)
        cards[index].task = nav.trip?.id
    }
    public func confirm(_ id: UUID) {
        guard canApprove, nav.checkpoint?.id == id else { return }
        nav.accept(id: id)
    }
    public func park() {
        guard nav.phase == .approval else { return }
        notice = nav.parkForReplacement() ? "" : nav.status
    }
    public func resume(_ request: String) {
        guard stable, !nav.parked.isEmpty else { return }
        guard TaskReference.parse(request) != nil else {
            notice = "这里只接受返回指令，例如「回到最初的任务」或「返回第二个任务」。"
            return
        }
        notice = ""
        nav.start(request, policy: policy)
    }
    public func resumeCard(_ index: Int) {
        guard let row = parked(index) else { return }
        resume(row.command)
    }
    public func change(_ index: Int) {
        guard stable, parked(index) != nil, !cards[index].closed else { return }
        let prior = cards[index]
        cards[index].draft = prior.changed ? prior.seed : prior.seed + "（手动修改）"
        notice = prior.changed ? "已还原原稿。可以再次尝试切回。" : "卡片内容已改动。试试切回这张卡，检查是否会误存。"
    }
    public func close(_ index: Int) {
        guard stable, parked(index) != nil, !cards[index].closed else { return }
        cards[index].closed = true
        if current == index { current = nil }
        notice = "已关闭练习卡片。试着切回，查看执行是否被阻止。重置后可以重新练习。"
    }
    public func stop() {
        nav.stop()
        notice = "已停止并清除暂存，已完成的写入不会撤回。可以重置练习。"
    }
    public func reset() {
        nav.reset()
        nav.clearHistory()
        current = nil
        cards = Self.defaults()
        path = []
        notice = ""
    }
    private func show(_ index: Int) {
        current = index
        path.append(cards[index].letter)
        if path.count > 16 { path.removeFirst() }
    }

    @MainActor private final class Stage: WindowReturning {
        weak var exercise: RelayPractice?
        let rehearsal = true
        let monitor = Monitor(id: 20614, label: "离线接力", bounds: CGRect(x: 0, y: 0, width: 640, height: 380))
        let button = WordBox("保存", Patch(0.68, 0.78, 0.25, 0.12), requiresReview: true)
        func prepare() async throws { try Task.checkCancellation() }
        func releaseInputs() {}
        func focus(_ index: Int) -> Focus {
            Focus(
                application: "接力卡片 " + String(index + 1), bundle: "practice.relay", process: 79,
                window: UInt32(index + 1), field: "正文", textFocus: true)
        }
        func returnToWindow(_ previous: Focus) async throws {
            try Task.checkCancellation()
            guard let exercise, let i = exercise.cards.indices.first(where: { focus($0).sameWindow(as: previous) }),
                !exercise.cards[i].closed
            else { throw SailError("原卡片已关闭，已拦截本次恢复。没有向其他卡片输入。") }
            exercise.show(i)
        }
        func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
            try Task.checkCancellation()
            guard let exercise, let index = exercise.current, !exercise.cards[index].closed else {
                throw SailError("这张练习卡片无法使用。")
            }
            let item = exercise.cards[index]
            var labels = [button]
            if !item.draft.isEmpty { labels.append(WordBox(item.draft, Patch(0.1, 0.1, 0.7, 0.3))) }
            return Snapshot(monitor: monitor, focus: focus(index), words: labels)
        }
        func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws {
            try Task.checkCancellation()
            guard let exercise, let index = exercise.current, verified.focus.sameWindow(as: focus(index)),
                !exercise.cards[index].closed, exercise.cards[index].saved.isEmpty
            else { throw SailError("练习卡片已关闭、切换或保存。") }
            switch item.action {
            case .text(let text):
                exercise.cards[index].draft += text
                exercise.cards[index].written += 1
                progress(text.count)
            case .click(let point, .single) where button.area.contains(point) && item.target == "保存":
                let draft = exercise.cards[index].draft
                exercise.cards[index].saved.append(draft)
            default: throw SailError("接力练习只允许在卡片中输入或保存。")
            }
        }
    }
}
