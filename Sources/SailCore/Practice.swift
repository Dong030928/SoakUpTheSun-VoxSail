import Combine
import Foundation

public struct NotebookEntry: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    public var body: String
    public var category: String
    public var icon: String
    public var archived = false
    public var starred = false
    public init(title: String, body: String, category: String, icon: String) {
        self.title = title
        self.body = body
        self.category = category
        self.icon = icon
    }
}

public struct PracticeLesson: Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let symbol: String
    public let instruction: String
    public let mode: DriveMode
    public static let all = [
        PracticeLesson(
            id: 1, title: "新建手记", symbol: "pencil.line", instruction: "点击「新建手记」，输入「周六去灯塔看日落」，点击「保存」", mode: .automatic),
        PracticeLesson(id: 2, title: "跟着做", symbol: "hand.tap", instruction: "点击「出海清单」，点击「星标此篇」，点击「返回」", mode: .coach),
        PracticeLesson(id: 3, title: "拖动归档", symbol: "archivebox", instruction: "把「码头集合点」拖到「已归档」", mode: .review),
        PracticeLesson(
            id: 4, title: "屏幕标注", symbol: "circle.dashed", instruction: "圈出「出海清单」并写上「出发前检查装备」", mode: .automatic),
        PracticeLesson(
            id: 5, title: "确认发送", symbol: "paperplane", instruction: "点击「灯塔日落」，点击「分享」，点击「模拟发送」", mode: .review),
    ]
}

/// A functional notebook with a logical point space. The view and driver use the same hit regions.
/// There is no network client or reference to an external event source in this surface.
@MainActor public final class PracticeSurface: WorkSurface, ObservableObject {
    public enum Page: Equatable { case list, editor, sharing }
    public enum Shelf: String, CaseIterable, Identifiable {
        case all = "全部手记"
        case stars = "我的星标"
        case archive = "已归档"
        public var id: String { rawValue }
        public var icon: String {
            switch self {
            case .all: return "books.vertical"
            case .stars: return "star"
            case .archive: return "archivebox"
            }
        }
    }
    public static let bounds = CGRect(x: 0, y: 0, width: 720, height: 386)
    public static let display = Monitor(id: 19971, label: "练习区", bounds: bounds)
    @Published public private(set) var entries = [NotebookEntry]()
    @Published public private(set) var page = Page.list
    @Published public private(set) var shelf = Shelf.all
    @Published public private(set) var selection: UUID?
    @Published public var draft = ""
    @Published public private(set) var banner = ""
    @Published public private(set) var offset = 0
    @Published public private(set) var sent = 0
    @Published public private(set) var hovered: String?
    public var rehearsal: Bool { true }
    public var selected: NotebookEntry? { entries.first { $0.id == selection } }
    public var filtered: [NotebookEntry] {
        entries.filter { entry in
            switch shelf {
            case .all: return !entry.archived
            case .archive: return entry.archived
            case .stars: return !entry.archived && entry.starred
            }
        }
    }
    public var shown: [NotebookEntry] { Array(filtered.dropFirst(offset).prefix(3)) }
    public var starLabel: String { selected?.starred == true ? "取消星标" : "星标此篇" }
    public init() { reset() }

    public func reset() {
        entries = [
            NotebookEntry(title: "灯塔日落", body: "从西岸步道出发，带上胶片相机。", category: "取景", icon: "sun.horizon"),
            NotebookEntry(title: "出海清单", body: "防晒衣、望远镜、饮用水和船票。", category: "准备", icon: "sailboat"),
            NotebookEntry(title: "码头集合点", body: "二号栈桥旁，蓝色路牌下见。", category: "路线", icon: "mappin.and.ellipse"),
        ]
        entries[0].starred = true
        selection = nil
        draft = ""
        banner = ""
        offset = 0
        sent = 0
        hovered = nil
        page = .list
        shelf = .all
    }
    public static func area(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Patch {
        Patch(x / bounds.width, y / bounds.height, w / bounds.width, h / bounds.height)
    }

    public var controls: [WordBox] {
        let area = Self.area
        switch page {
        case .list:
            var words = [WordBox("新建手记", area(34, 127, 140, 36))]
            words += Shelf.allCases.enumerated().map { i, s in
                WordBox(s.rawValue, area(32, 185 + Double(i) * 40, 144, 34))
            }
            words += shown.enumerated().map { i, n in
                WordBox(n.title, area(294, 129 + Double(i) * 77, min(282, 5 + Double(n.title.count) * 14), 21))
            }
            return words
        case .editor:
            return [
                WordBox("返回", area(34, 55, 76, 35)), WordBox("正文", area(55, 115, 610, 178)),
                WordBox("保存", area(575, 313, 90, 37)),
                WordBox("分享", area(478, 313, 80, 37)),
                WordBox(starLabel, area(55, 313, 100, 37)),
            ]
        case .sharing:
            return [WordBox("取消", area(257, 246, 96, 36)), WordBox("模拟发送", area(369, 246, 112, 36))]
        }
    }
    public func box(_ label: String) -> Patch {
        controls.first { $0.text == label }?.area ?? Patch(0, 0, 0.01, 0.01)
    }
    public func prepare() async throws { try Task.checkCancellation() }
    public func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
        try Task.checkCancellation()
        var words = controls
        if page == .editor && !draft.isEmpty { words.append(WordBox(draft, Self.area(70, 127, 570, 64))) }
        let focus = Focus(
            application: "晴屿手记", bundle: "practice.notebook", process: 78, window: 1,
            field: page == .editor ? "文章" : nil)
        return Snapshot(monitor: Self.display, focus: focus, words: words, mouse: Spot(0.5, 0.5))
    }
    public func releaseInputs() {}
    public func activate(_ label: String) throws {
        banner = ""
        switch page {
        case .list:
            if let shelf = Shelf(rawValue: label) {
                self.shelf = shelf
                offset = 0
            } else if label == "新建手记" {
                draft = ""
                selection = nil
                page = .editor
            } else if let note = shown.first(where: { $0.title == label }) {
                selection = note.id
                draft = note.title + "\n" + note.body
                page = .editor
            } else {
                throw SailError("练习区的这个位置没有按钮。")
            }
        case .editor:
            switch label {
            case "保存":
                guard !draft.trimmed.isEmpty else { throw SailError("先在手记里输入一些内容。") }
                let lines = draft.trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                let title = String(lines[0].prefix(32))
                let body = String(draft.trimmed.dropFirst(title.count)).trimmed
                if let index = entries.firstIndex(where: { $0.id == selection }) {
                    entries[index].title = title
                    entries[index].body = body
                } else {
                    entries.insert(
                        NotebookEntry(title: title, body: body, category: "随笔", icon: "text.alignleft"), at: 0)
                    shelf = .all
                }
                page = .list
                offset = 0
                banner = "已保存「\(title)」"
            case "正文": break
            case "返回":
                page = .list
                offset = 0
            case "分享": page = .sharing
            case "星标此篇", "取消星标":
                guard let i = entries.firstIndex(where: { $0.id == selection }) else { throw SailError("请先保存这篇手记。") }
                entries[i].starred.toggle()
                banner = entries[i].starred ? "已加入我的星标" : "已取消星标"
            default: throw SailError("这个操作不适用于编辑页面。")
            }
        case .sharing:
            guard label == "模拟发送" || label == "取消" else { throw SailError("请完成或取消模拟发送。") }
            if label == "模拟发送" {
                sent += 1
                banner = "模拟发送成功，没有发给任何人"
            }
            page = .editor
        }
    }
    public func dropNote(_ title: String, into target: Shelf) throws {
        guard page == .list, let i = entries.firstIndex(where: { $0.title == title }) else {
            throw SailError("找不到这篇手记。")
        }
        switch target {
        case .all: entries[i].archived = false
        case .stars:
            entries[i].starred = true
            entries[i].archived = false
        case .archive: entries[i].archived = true
        }
        offset = 0
        banner = "「\(title)」已移到\(target.rawValue)"
    }
    public func scroll(_ lines: Int) {
        offset = min(max(0, filtered.count - 3), max(0, offset + (lines < 0 ? 1 : -1)))
    }
    public func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws
    {
        try Task.checkCancellation()
        func target(_ p: Spot) throws -> String {
            guard let name = controls.first(where: { $0.area.contains(p) })?.text else {
                throw SailError("没有点中练习区的控件。")
            }
            return name
        }
        switch item.action {
        case .launch(let app):
            guard ["手记", "晴屿手记", "备忘录", "笔记"].contains(app) else { throw SailError("练习区只能打开晴屿手记。") }
            page = .list
        case .click(let p, _), .modifiedClick(let p, _): try activate(target(p))
        case .hover(let p): hovered = try target(p)
        case .drag(let p, let end):
            let name = try target(p)
            guard let shelf = Shelf(rawValue: try target(end)) else { throw SailError("请把手记拖到左侧分类。") }
            try dropNote(name, into: shelf)
        case .text(let value):
            guard page == .editor else { throw SailError("请先新建或选中一篇手记。") }
            for (i, c) in value.enumerated() {
                try Task.checkCancellation()
                draft.append(c)
                progress(i + 1)
                if i < 40 { try await Task.sleep(for: .milliseconds(36)) }
            }
        case .key(let key):
            switch key.description {
            case "command+n" where page == .list: try activate("新建手记")
            case "command+s" where page == .editor: try activate("保存")
            case "escape" where page != .list: try activate(page == .sharing ? "取消" : "返回")
            case "return" where page == .editor: draft += "\n"
            case "delete" where page == .editor && !draft.isEmpty: draft.removeLast()
            default: throw SailError("手记练习支持 ⌘N、⌘S、Esc、删除和回车。")
            }
        case .scroll(let lines, _): scroll(lines)
        case .hold(_, let ms): try await Task.sleep(for: .milliseconds(ms))
        default: throw SailError("练习动作无效。")
        }
    }
}
