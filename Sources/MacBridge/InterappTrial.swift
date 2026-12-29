import AppKit
import ApplicationServices
import Foundation
import SailCore
import ScreenCaptureKit

/// The only targets of a trial are the two controls and the fixed phrase in our
/// bundled child. Never accept a caller-provided PID, executable, command or region.
struct TrialContract {
    static let sample = "去海边散步 Ocean 27"
    static let labels = ["开始编辑", "完成记录"]
    static let buttons = [
        CGRect(x: 32, y: 252, width: 216, height: 56), CGRect(x: 392, y: 252, width: 216, height: 56),
    ]
    static let frame = CGRect(x: 0, y: 0, width: 640, height: 340)
    static func permits(_ act: SailAction, at step: Int) -> Bool {
        switch (step, act) {
        case (0, .click(let p, .single)), (2, .click(let p, .single)):
            return p.valid && buttons[step / 2].insetBy(dx: 4, dy: 4).contains(p.inRect(frame))
        case (1, .text(let s)): return s == sample
        default: return false
        }
    }
}

public struct TrialReadings: Sendable {
    public let frames: Int
    public let inferences: Int
    public let checks: Int
    public let clicks: Int
    public let letters: Int
}

@MainActor private final class InterappSurface: WorkSurface {
    let rehearsal = false
    private let process = Process()
    private let feedback = Pipe()
    private var reply = Data()
    private var targetID: CGWindowID = 0
    private var area = CGRect.zero
    private var filter: SCContentFilter?
    private var strict = false
    private var step = 0
    private let capture = FramePump()
    private var simulatedLocation = CGPoint.zero
    private let viewOnly: Bool
    private var startingPointer: CGPoint?
    private var count = 0
    private var reads = 0
    private var authorityChecks = 0
    private var blocked = false
    private var location: URL?
    private var letters = 0
    private var clicks = 0
    private lazy var driver = InputDriver(
        emit: { [weak self] in self?.route($0) },
        position: { [weak self] in self?.simulatedLocation ?? .zero },
        restore: { [weak self] in self?.simulatedLocation = $0 })
    var results: TrialReadings {
        TrialReadings(frames: count, inferences: reads, checks: authorityChecks, clicks: clicks, letters: letters)
    }

    private let inspection: PreviewCard?
    init(viewOnly: Bool) {
        self.viewOnly = viewOnly
        inspection = nil
    }
    init(readOnly card: PreviewCard) {
        viewOnly = true
        inspection = card
    }
    private var pid: pid_t { process.processIdentifier }
    private var console: Monitor { Monitor(id: targetID, label: "隔离窗口", bounds: area) }

    func open() async throws {
        guard SystemView.canReadScreen() else { throw SailError("请先允许声帆录屏，授权后可能要重新打开应用。") }
        if !viewOnly { try checkPermission() }
        let folder = Bundle.main.bundleURL
        let candidate: URL
        if folder.pathExtension == "app" {
            let helper = folder.appendingPathComponent("Contents/Helpers/声帆试验窗.app")
            guard let bundle = Bundle(url: helper), bundle.bundleIdentifier == "net.voxsail.mac.trialtarget",
                let executable = bundle.executableURL,
                executable.lastPathComponent == "VoxSailTarget",
                executable.path == executable.resolvingSymlinksInPath().path
            else {
                throw SailError("未找到完整的内置试验窗口，请重新构建应用。")
            }
            candidate = executable
        } else {
            guard viewOnly, let current = Bundle.main.executableURL else { throw SailError("请从声帆应用中启动测试。") }
            candidate = current.deletingLastPathComponent().appendingPathComponent("VoxSailTarget")
        }
        location = candidate.resolvingSymlinksInPath()
        process.executableURL = candidate
        process.arguments = [
            String(SystemView.thisPID), String(EventMark.cookie),
            inspection?.rawValue ?? (viewOnly ? "view" : "test"),
        ]
        process.standardOutput = feedback
        process.standardInput = FileHandle.nullDevice
        let fd = feedback.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw SailError("无法打开试验回执通道。") }
        try process.run()
        let receipt = try await readReceipt()
        guard receipt.hasPrefix("window "), let id = UInt32(receipt.dropFirst(7)), id > 0 else {
            throw SailError("临时窗口没有返回有效编号。")
        }
        targetID = id
        if !viewOnly {
            guard let client = NSRunningApplication(processIdentifier: pid) else { throw SailError("试验进程未就绪。") }
            NSApp.yieldActivation(to: client)
            _ = client.activate(options: [])
            try await Applications.waitForFront(client)
        }
        try await Task.sleep(for: .milliseconds(280))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let window = content.windows.first(where: {
                $0.windowID == id && $0.owningApplication?.processID == self.pid && $0.isOnScreen
            }), window.frame.size == TrialContract.frame.size
        else {
            throw SailError("找不到预期大小的临时窗口。未截取其他画面。")
        }
        area = window.frame
        filter = SCContentFilter(desktopIndependentWindow: window)
        startingPointer = SystemView.mouse
        try validateWindow()
    }

    private func readReceipt() async throws -> String {
        for _ in 0..<200 {
            try Task.checkCancellation()
            guard process.isRunning else { throw SailError("临时窗口已关闭。") }
            var bytes = [UInt8](repeating: 0, count: 90)
            let n = Darwin.read(feedback.fileHandleForReading.fileDescriptor, &bytes, 90)
            if n > 0 { reply.append(contentsOf: bytes.prefix(n)) }
            if reply.count > 200 { throw SailError("临时窗口返回了异常回执。") }
            if let i = reply.firstIndex(of: 10) {
                let line = String(decoding: reply[..<i], as: UTF8.self)
                reply.removeSubrange(...i)
                if line == "takeover" { throw SailError("检测到人工接管，已终止试验。") }
                return line
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SailError("等待临时窗口响应超时。请检查辅助功能权限，然后重新打开声帆。")
    }

    private func checkPermission() throws {
        guard SystemView.canControl(), CGPreflightPostEventAccess() else {
            throw SailError("请开启「辅助功能」，然后重新打开声帆。")
        }
        guard SystemView.canListen() else { throw SailError("请允许「输入监控」，用于检测你接手。") }
    }
    private func validateWindow() throws {
        try Task.checkCancellation()
        guard !blocked, process.isRunning, pid > 1, targetID > 0,
            let client = NSRunningApplication(processIdentifier: pid),
            client.executableURL?.resolvingSymlinksInPath() == location,
            let row = SystemView.windows().first(where: { $0.process == pid && $0.id == targetID }),
            row.bounds == area
        else { throw SailError("临时窗口已移动或关闭，已停止。") }
        if viewOnly { return }
        try checkPermission()
        guard SystemView.foreground?.processIdentifier == pid, !SystemView.current().0.secure else {
            throw SailError("试验窗口失去焦点，未向其他窗口发送任何输入。")
        }
        if let p = startingPointer {
            let now = SystemView.mouse
            guard hypot(now.x - p.x, now.y - p.y) < 5 else { throw SailError("检测到鼠标移动，已交还控制。") }
        }
        authorityChecks += 1
    }
    func close() {
        blocked = true
        releaseInputs()
        filter = nil
        if process.isRunning { process.terminate() }
        try? feedback.fileHandleForReading.close()
    }
    func prepare() async throws { try validateWindow() }
    func awaitNeutralInput() async throws {
        try validateWindow()
        strict = true
    }
    func releaseInputs() {
        driver.releaseAll()
        capture.clear()
    }

    func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
        try validateWindow()
        let focus = Focus(
            application: "试验窗口", bundle: "net.voxsail.mac.trialtarget", process: pid,
            window: targetID, field: viewOnly ? nil : AccessibilityProbe.focused(process: pid)?.identifier)
        guard let filter else { throw SailError("试验捕获源已经关闭。") }
        if need == .metadata { return Snapshot(monitor: console, focus: focus) }
        let config = SCStreamConfiguration()
        config.width = Int(area.width * 2)
        config.height = Int(area.height * 2)
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let picture = try await capture.read(filter, config: config, fps: 30, verify: strict)
        strict = false
        count += 1
        var words = [WordBox]()
        if need == .words {
            words = try await TextVision.readFrame(picture)
            reads += 1
        }
        try validateWindow()
        return Snapshot(monitor: console, focus: focus, image: picture, words: words)
    }
    private func route(_ event: CGEvent) {
        // A directed event does not need to move the user's global cursor.
        guard !viewOnly, EventMark.isOurOwn(event), !blocked, process.isRunning, pid > 1,
            SystemView.foreground?.processIdentifier == pid
        else {
            blocked = true
            return
        }
        switch event.type {
        case .mouseMoved:
            simulatedLocation = event.location
            return
        case .leftMouseDown, .leftMouseUp:
            let p = console.normalized(event.location)
            guard TrialContract.permits(.click(p, .single), at: step) else {
                blocked = true
                return
            }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(targetID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(targetID))
        case .keyDown, .keyUp:
            guard step == 1, letters < TrialContract.sample.count else {
                blocked = true
                return
            }
            let expected = String(TrialContract.sample.dropFirst(letters).prefix(1))
            var units = [UniChar](repeating: 0, count: 16)
            var n = 0
            event.keyboardGetUnicodeString(maxStringLength: 16, actualStringLength: &n, unicodeString: &units)
            guard String(decoding: units.prefix(n), as: UTF16.self) == expected else {
                blocked = true
                return
            }
            if event.type == .keyUp { letters += 1 }
        default:
            blocked = true
            return
        }
        event.postToPid(pid)
    }
    func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws {
        guard !viewOnly, TrialContract.permits(item.action, at: step),
            verified.monitor == console, verified.focus.window == targetID, verified.focus.process == pid
        else {
            throw SailError("试验只接受预设按钮和固定短句。")
        }
        try validateWindow()
        if let point = item.action.point {
            try SystemView.checkOwner(at: console.position(point), expected: verified.focus)
        }
        try await driver.apply(
            item.action, on: console, speed: .regular,
            guardInput: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.validateWindow()
            }, progress: progress)
        try validateWindow()
        let receipt = try await readReceipt()
        guard receipt == ["editing", "typed \(TrialContract.sample.count)", "complete"][step] else {
            throw SailError("试验窗口的第 \(step+1) 步回执不符合预期，未继续。")
        }
        if step != 1 { clicks += 1 }
        step += 1
    }
}

@MainActor public enum InterappTrial {
    public static func inspect() async throws -> TrialReadings {
        let isolated = InterappSurface(viewOnly: true)
        defer { isolated.close() }
        try await isolated.open()
        let view = try await isolated.observe(.words, displayID: nil)
        for (i, label) in TrialContract.labels.enumerated() {
            let match = try WordLocator.locate(label, in: view.words)
            guard TrialContract.permits(.click(match.area.center, .single), at: i * 2) else {
                throw SailError("识别到了按钮文字，但位置没有落在按钮内。")
            }
        }
        return isolated.results
    }
    // Only the explicit button in the signed app calls this. CLI diagnostics are read-only.
    public static func start(progress: @escaping (String) -> Void) async throws -> TrialReadings {
        let isolated = InterappSurface(viewOnly: false)
        let navigation = Navigator(surface: isolated)
        defer {
            navigation.stop()
            isolated.close()
        }
        progress("正在创建临时窗口，请松开键鼠。")
        try await isolated.open()
        let since = ContinuousClock.now
        navigation.start(
            "点击「开始编辑」，输入「\(TrialContract.sample)」，点击「完成记录」",
            policy: NavigationPolicy(mode: .automatic, pace: .brisk, steps: 3, keepPictures: false))
        var last = ""
        while navigation.phase.active {
            try Task.checkCancellation()
            guard since.duration(to: .now) < .seconds(32) else { throw SailError("试验已超时。") }
            if navigation.phase == .approval, let question = navigation.checkpoint {
                guard TrialContract.permits(question.item.action, at: navigation.trip?.steps.count ?? -1) else {
                    throw SailError("未批准额外步骤。")
                }
                navigation.accept(id: question.id)
            }
            if last != navigation.phase.title {
                last = navigation.phase.title
                progress("临时窗口 · " + last)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        let result = isolated.results
        guard navigation.phase == .finished, result.clicks == 2, result.letters == TrialContract.sample.count,
            result.inferences >= 2
        else { throw SailError(navigation.status) }
        return result
    }
}

/// This mode authorizes reading a single child window only. The children
/// are all centered, have the same title, and cannot become key windows.
private enum PreviewCard: String, CaseIterable {
    case morning, book, camp
    var digits: String {
        switch self {
        case .morning: "2749"
        case .book: "8253"
        case .camp: "6637"
        }
    }
}

@MainActor private final class PassiveRelay: WindowReturning {
    let rehearsal = true
    private struct Card {
        let surface: InterappSurface
        let identity: Focus
        let stamp: PreviewCard
    }
    private var openCards = [Card]()
    private var retired = [TrialReadings]()
    private var active: Card?
    var verified = [String]()
    var requests = 0
    var denied = 0
    var restored = [String]()
    var receipts: [TrialReadings] { retired + openCards.map { $0.surface.results } }

    func prepare() async throws { try Task.checkCancellation() }
    func releaseInputs() { active?.surface.releaseInputs() }
    func close() {
        for card in openCards { card.surface.close() }
        openCards.removeAll()
        active = nil
    }
    func remove(_ stamp: PreviewCard) throws {
        guard let index = openCards.firstIndex(where: { $0.stamp == stamp }) else { throw SailError("试验卡片已关闭。") }
        let card = openCards.remove(at: index)
        if active?.stamp == stamp { active = nil }
        retired.append(card.surface.results)
        card.surface.close()
    }
    func open(_ stamp: PreviewCard) async throws {
        let surface = InterappSurface(readOnly: stamp)
        do {
            try await surface.open()
            let record = try await surface.observe(.metadata, displayID: nil)
            guard !openCards.contains(where: {
                $0.identity.window == record.focus.window || $0.identity.process == record.focus.process || $0.stamp == stamp
            }) else { throw SailError("试验窗口的身份不独立。") }
            let card = Card(surface: surface, identity: record.focus, stamp: stamp)
            openCards.append(card)
            active = card
        } catch {
            surface.close()
            throw error
        }
    }
    func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
        guard let current = active else { throw SailError("没有选中的只读练习窗。") }
        let view = try await current.surface.observe(need, displayID: displayID)
        guard active?.identity == current.identity, view.focus.sameWindow(as: current.identity),
            displayID == nil || displayID == view.monitor.id
        else { throw SailError("捕获到的画面不属于指定的试验窗。") }
        if need == .words {
            let tags = view.words.filter { (0.38...0.69).contains($0.area.center.y) }
                .flatMap { $0.text.filter(\.isNumber) }
            guard String(tags) == current.stamp.digits else { throw SailError("没有在原窗口里读到对应的四位练习编号。") }
            verified.append(String(tags))
        }
        return view
    }
    func returnToWindow(_ focus: Focus) async throws {
        try Task.checkCancellation()
        requests += 1
        guard let exact = openCards.first(where: { $0.identity.sameWindow(as: focus) }) else {
            denied += 1
            throw SailError("原试验窗口已关闭。")
        }
        // This changes only the source filter. It may never activate a user
        // application, post an event or pass a click to any target.
        active = exact
        restored.append(exact.stamp.digits)
    }
    var attempts = 0
    func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws {
        attempts += 1
        throw SailError("只读试验不允许向任何窗口发送输入。")
    }
}

extension InterappTrial {
    /// Check the Navigator against separate real AppKit processes without
    /// approving even one action. No accessibility or keyboard fallback.
    public static func inspectRelay() async throws -> String {
        let desk = PassiveRelay()
        let nav = Navigator(surface: desk)
        defer {
            nav.stop()
            desk.close()
        }
        let policy = NavigationPolicy(mode: .review, pace: .brisk, keepPictures: false)
        var tickets = Set<UUID>()
        var path = [String]()
        func check(_ words: String, expected: PreviewCard, label: Int, refusal: Bool = false) async throws {
            let before = desk.verified.count
            nav.start(words, policy: policy)
            for _ in 0..<1000 {
                if !nav.running || nav.phase == .approval { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            if refusal {
                guard nav.phase == .failed, nav.checkpoint == nil, desk.verified.count == before, desk.denied == 1
                else { throw SailError("同名新窗口替代了已关闭的进程。") }
                return
            }
            guard nav.phase == .approval, let item = nav.checkpoint, tickets.insert(item.id).inserted,
                item.item.target == TrialContract.labels[label],
                TrialContract.permits(item.item.action, at: label * 2),
                desk.verified.count > before, desk.verified.dropFirst(before).allSatisfy({ $0 == expected.digits })
            else { throw SailError("未能在只读窗口核对原目标。\(nav.status)") }
            path.append(expected.digits)
            guard nav.parkForReplacement() else { throw SailError("只读任务无法放回列表。") }
        }
        for (index, page) in PreviewCard.allCases.enumerated() {
            try await desk.open(page)
            let label = index % 2
            try await check("点击「\(TrialContract.labels[label])」", expected: page, label: label)
        }
        try await check("回到最初的任务", expected: .morning, label: 0)
        try await check("返回第二个任务", expected: .book, label: 1)
        try await check("返回第三个任务", expected: .camp, label: 0)
        try desk.remove(.morning)
        try await desk.open(.morning)
        let replacement = try await desk.observe(.words, displayID: nil)
        guard replacement.image != nil, desk.verified.last == PreviewCard.morning.digits else {
            throw SailError("没有读到同名替代窗口。")
        }
        try await check("返回第一个任务", expected: .morning, label: 0, refusal: true)
        try await check("返回第二个任务", expected: .book, label: 1)
        let results = desk.receipts
        // Receipts are the retired A, still-open B and C, then replacement A.
        // We inspect the replacement once as a control. Attempting to resume
        // the retired task must stop *before* a second read of the new one.
        let reads = results.map(\.inferences)
        guard results.count == 4, results.allSatisfy({ $0.clicks == 0 && $0.letters == 0 }),
            reads[0] >= 2, reads[1] >= 3, reads[2] >= 2, reads[3] == 1,
            desk.attempts == 0, desk.requests == 5, desk.denied == 1,
            desk.restored == ["2749", "8253", "6637", "8253"], tickets.count == 7
        else {
            throw SailError("只读试验读数 \(reads)，找回 \(desk.requests)，拒绝 \(desk.denied)，预览 \(tickets.count)。")
        }
        return "四个进程 · " + path.joined(separator: " → ")
            + " · 已拒绝同名替代窗 · \(desk.verified.count) 次读数 · 零输入"
    }
}
