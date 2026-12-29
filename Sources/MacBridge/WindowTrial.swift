import AppKit
import SailCore
import ScreenCaptureKit

/// The test controls below are ordinary AppKit views. They exist only while the explicit
/// self-check or the user-started three-window relay runs. Input never targets another app.
@MainActor final class TrialPanel: NSPanel {
    var touched: (() -> Void)?
    var deliveringTrialEvents = false
    override func sendEvent(_ event: NSEvent) {
        if !deliveringTrialEvents, let touched, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        {
            touched()
            return
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// The test delivers UTF-16 already composed by the local driver. Keep this one
// control independent of the current input method and the user's text substitutions.
@MainActor final class TrialField: NSTextView {
    override func keyDown(with event: NSEvent) {
        guard isEditable, let text = event.characters, !text.isEmpty else { return }
        insertText(text, replacementRange: selectedRange())
    }
}

@MainActor final class TrialNotebook: NSObject {
    let panel: TrialPanel
    let field = TrialField(frame: NSRect(x: 34, y: 116, width: 572, height: 78))
    let headline = NSTextField(labelWithString: "声帆  ·  本机窗口测试")
    let status = NSTextField(labelWithString: "只在此窗口内操作，将自动关闭")
    var beginCount = 0
    var submitCount = 0
    var stored = ""
    private(set) var firstButton: NSButton!
    private(set) var lastButton: NSButton!
    private(set) var accepted = [String]()
    private(set) var mistakes = 0
    private var twoPages = false
    private var selecting = false

    override init() {
        panel = TrialPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 340),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.backgroundColor = .white
        panel.hasShadow = false
        panel.title = "声帆的隔离测试窗口"
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.level = .floating
        panel.center()
        let area = panel.contentView!
        func label(_ text: NSTextField, _ y: CGFloat, _ size: CGFloat) {
            text.font = .systemFont(ofSize: size, weight: .medium)
            text.textColor = .textColor
            text.frame = NSRect(x: 34, y: y, width: 570, height: 36)
            area.addSubview(text)
        }
        label(headline, 275, 23)
        label(status, 224, 18)
        field.font = .systemFont(ofSize: 25)
        field.backgroundColor = NSColor(calibratedRed: 0.91, green: 0.95, blue: 1, alpha: 1)
        field.textContainerInset = NSSize(width: 12, height: 18)
        field.isEditable = false
        field.isRichText = false
        field.allowsUndo = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isAutomaticTextCompletionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        area.addSubview(field)
        func button(_ name: String, _ x: CGFloat, _ action: Selector) -> NSButton {
            let b = NSButton(title: name, target: self, action: action)
            b.bezelStyle = .regularSquare
            b.font = .systemFont(ofSize: 22, weight: .medium)
            b.frame = NSRect(x: x, y: 33, width: 216, height: 54)
            area.addSubview(b)
            return b
        }
        firstButton = button("开始编辑", 34, #selector(begin))
        lastButton = button("完成记录", 390, #selector(commit))
    }

    // The first page deliberately has two identical native buttons. On the next page
    // the text field is emptied and both actions trade places. No coordinates are
    // available to the command parser, Vision or the navigation layer.
    func showTwoPages() {
        twoPages = true
        selecting = true
        status.stringValue = "两页手记 · 第一页"
        lastButton.title = "开始编辑"
        lastButton.action = #selector(begin)
        firstButton.action = #selector(wrong)
    }
    func changeLayout() {
        let a = firstButton.frame.origin
        firstButton.setFrameOrigin(lastButton.frame.origin)
        lastButton.setFrameOrigin(a)
        status.stringValue = "页面已更新"
        panel.displayIfNeeded()
    }
    @objc private func wrong() { mistakes += 1 }
    private func firstPageBegan() {
        firstButton.title = "进入下一页"
        firstButton.action = #selector(commit)
        lastButton.title = "重新选择"
        lastButton.action = #selector(wrong)
        selecting = false
    }
    private func advance() {
        field.string = ""
        firstButton.title = "开始编辑"
        firstButton.action = #selector(begin)
        lastButton.title = "完成记录"
        lastButton.action = #selector(commit)
        status.stringValue = "两页手记 · 第二页"
    }

    @objc private func begin() {
        if selecting { firstPageBegan() }
        beginCount += 1
        field.isEditable = true
        panel.makeFirstResponder(field)
        status.stringValue = "正在编辑"
    }
    @objc private func commit() {
        submitCount += 1
        stored = field.string
        field.isEditable = false
        panel.makeFirstResponder(nil)
        accepted.append(stored)
        if twoPages && accepted.count == 1 {
            advance()
        } else {
            status.stringValue = "内容已保留在临时窗口"
        }
    }
}

/// Active input is restricted to a concrete in-process NSWindow. The normal InputDriver
/// constructs all press/release pairs. This sink never calls CGEvent.post or moves the user's cursor.
@MainActor final class TrialWindowSurface: WorkSurface {
    var relayText: String?
    /// Exercise-only tap on confirmed key pairs. No synthetic interruption
    /// is counted until the editable NSTextView received the key events.
    var keyReceipt: (@MainActor (String) -> Void)?
    let notebook = TrialNotebook()
    var panel: NSWindow { notebook.panel }
    let rehearsal = false
    var captureDurations: [Int] = []
    var recognitionDurations: [Int] = []
    var actionDurations: [Int] = []
    var grabbed = 0
    var readCount = 0
    var delivered = 0
    var hits = 0
    var keys = 0
    var lastWords = [String]()
    let pump = FramePump()
    var single = false
    var speaking = false
    private var strict = false
    func awaitNeutralInput() async throws {
        try Task.checkCancellation()
        strict = true
    }
    private var filter: SCContentFilter?
    private var mouse = CGPoint(x: 1, y: 1)
    private var queue = [CGEvent]()
    private lazy var driver = InputDriver(
        emit: { [weak self] event in
            if event.type == .mouseMoved || event.type == .leftMouseDragged { self?.mouse = event.location }
            self?.queue.append(event)
        }, position: { [weak self] in self?.mouse ?? .zero }, restore: { [weak self] point in self?.mouse = point })
    var display: Monitor {
        Monitor(id: 6101, label: "本机窗口", bounds: CGRect(origin: .zero, size: panel.frame.size))
    }
    func prepare() async throws {
        try Task.checkCancellation()
        guard panel.isVisible else { throw SailError("测试窗口不可见。") }
    }
    func open(viewOnly: Bool = false) async throws {
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(420))
        guard panel.isVisible && panel.windowNumber > 0 else { throw SailError("未能建立原生窗口。") }
        if !viewOnly && SystemView.canReadScreen() {
            let set = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard
                let target = set.windows.first(where: {
                    $0.windowID == CGWindowID(panel.windowNumber)
                        && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
                })
            else { throw SailError("未找到测试进程自己的窗口，停止捕获。") }
            filter = SCContentFilter(desktopIndependentWindow: target)
            print("窗口来源  ScreenCaptureKit · 仅当前测试窗口")
        } else {
            print(viewOnly ? "窗口来源  AppKit · 仅本进程练习视图" : "窗口来源  AppKit 视图缓存 · 未授权屏幕捕获")
        }
    }

    func observe(_ need: CaptureNeed, displayID: UInt32?) async throws -> Snapshot {
        try Task.checkCancellation()
        guard panel.isVisible, let area = panel.contentView else { throw SailError("测试窗口已关闭。") }
        let focus = Focus(
            application: "声帆窗口测试", bundle: "net.voxsail.windowcheck",
            process: ProcessInfo.processInfo.processIdentifier, window: UInt32(panel.windowNumber),
            field: panel.firstResponder === notebook.field ? "正文" : nil)
        if need == .metadata { return Snapshot(monitor: display, focus: focus) }
        panel.displayIfNeeded()
        let before = ProcessInfo.processInfo.systemUptime
        let image: CGImage
        if let filter {
            let config = SCStreamConfiguration()
            config.width = Int(panel.frame.width * 2)
            config.height = Int(panel.frame.height * 2)
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            config.capturesAudio = false
            if single {
                image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            } else {
                image = try await pump.read(filter, config: config, fps: 30, verify: strict)
            }
            strict = false
            grabbed += 1
        } else {
            guard let bitmap = area.bitmapImageRepForCachingDisplay(in: area.bounds) else {
                throw SailError("无法读取测试视图。")
            }
            area.cacheDisplay(in: area.bounds, to: bitmap)
            guard let result = bitmap.cgImage else { throw SailError("测试视图没有输出。") }
            image = result
        }
        let arrived = ProcessInfo.processInfo.systemUptime
        captureDurations.append(Int((arrived - before) * 1000))
        var words = [WordBox]()
        if need == .words {
            words = try await TextVision.readFrame(image)
            recognitionDurations.append(Int((ProcessInfo.processInfo.systemUptime - arrived) * 1000))
            lastWords = words.map(\.text)
            readCount += 1
        }
        return Snapshot(monitor: display, focus: focus, image: image, words: words, mouse: display.normalized(mouse))
    }

    func refine(_ term: String, in scene: Snapshot) async throws -> [WordBox] {
        try await TextVision.refine(term, scene: scene)
    }
    func releaseInputs() {
        pump.clear()
        driver.releaseAll()
        queue = []
    }
    private func deliverKeys(_ batch: [CGEvent]) throws {
        guard panel.firstResponder === notebook.field, notebook.field.isEditable else {
            throw SailError("临时文本框没有焦点。")
        }
        for event in batch {
            guard panel.isVisible, EventMark.isOurOwn(event), event.type == .keyDown || event.type == .keyUp else {
                throw SailError("出现临时窗口不支持的事件。")
            }
            var units = [UniChar](repeating: 0, count: 32)
            var length = 0
            event.keyboardGetUnicodeString(
                maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
            let value = String(decoding: units.prefix(length), as: UTF16.self)
            guard !value.isEmpty,
                let native = NSEvent.keyEvent(
                    with: event.type == .keyDown ? .keyDown : .keyUp,
                    location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: value,
                    charactersIgnoringModifiers: value,
                    isARepeat: false, keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
            else { throw SailError("按键事件无效。") }
            panel.sendEvent(native)
            if event.type == .keyDown { keys += 1 }
        }
    }
    func perform(_ item: PlanItem, verified: Snapshot, progress: @escaping @MainActor (Int) -> Void) async throws {
        switch item.action {
        case .click(_, .single), .text("去海边散步 Ocean 27"), .text("明天见 🌅 Mac 42"): break
        case .text(let value) where value == relayText && !value.isEmpty && value.count <= 20: break
        case .text(let value) where speaking && !value.isEmpty && value.count <= 12: break
        default: throw SailError("自检窗口拒绝预设以外的输入。")
        }
        queue = []
        var rejected: Error?
        try await driver.apply(
            item.action, on: display, speed: .brisk,
            guardInput: { [weak self] in
                if let rejected { throw rejected }
                guard let self, self.panel.isVisible else { throw SailError("窗口已关闭。") }
            },
            progress: { [weak self] count in
                guard let self else { return }
                if let receive = self.keyReceipt {
                    let events = self.queue
                    self.queue = []
                    do {
                        guard events.map(\.type) == [.keyDown, .keyUp] else { throw SailError("练习按键没有配对。") }
                        try self.deliverKeys(events)
                    } catch {
                        rejected = error
                        return
                    }
                    progress(count)
                    receive(self.notebook.field.string)
                } else {
                    progress(count)
                }
            })
        if let rejected { throw rejected }
        let sent = ProcessInfo.processInfo.systemUptime
        let batch = queue
        queue = []
        try Task.checkCancellation()
        for event in batch
        where event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .keyDown
            || event.type == .keyUp
        {
            guard EventMark.isOurOwn(event), panel.isVisible else { throw SailError("事件来源无效。") }
        }
        if let down = batch.first(where: { $0.type == .leftMouseDown }),
            let up = batch.last(where: { $0.type == .leftMouseUp })
        {
            func pointer(_ event: CGEvent, _ type: NSEvent.EventType) throws -> NSEvent {
                let point = NSPoint(x: event.location.x, y: panel.frame.height - event.location.y)
                guard panel.contentView?.bounds.contains(point) == true,
                    let native = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: delivered + 1, clickCount: 1, pressure: 1)
                else { throw SailError("鼠标事件越出测试窗口。") }
                return native
            }
            let start = try pointer(down, .leftMouseDown)
            let end = try pointer(up, .leftMouseUp)
            guard let hit = panel.contentView?.hitTest(start.locationInWindow), hit is NSButton else {
                throw SailError("视觉点按未命中原生按钮。")
            }
            // NSButton enters a nested tracking loop, so its mouse-up must already be available.
            notebook.panel.deliveringTrialEvents = true
            defer { notebook.panel.deliveringTrialEvents = false }
            NSApp.postEvent(end, atStart: true)
            panel.sendEvent(start)
            hits += 1
        } else {
            if !batch.isEmpty { try deliverKeys(batch) }
        }
        delivered += 1
        actionDurations.append(Int((ProcessInfo.processInfo.systemUptime - sent) * 1000))
    }
}

@MainActor public enum WindowTrial {}
