import AppKit

// A deliberately small, separate AppKit client. It owns no control or capture
// capability and accepts no command language. It only reports fixed receipts.
@MainActor private final class TestCard: NSWindow {
    var interactive = false
    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { interactive }
}

@MainActor private final class SampleText: NSTextView {
    override func keyDown(with event: NSEvent) {
        guard isEditable, let snippet = event.characters, !snippet.isEmpty else { return }
        insertText(snippet, replacementRange: selectedRange())
    }
}

@MainActor private final class CardDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private let peer: pid_t
    private let stamp: Int64
    private let preview: Bool
    private let marker: String?
    private let field = SampleText(frame: NSRect(x: 32, y: 119, width: 576, height: 76))
    private let message = NSTextField(labelWithString: "自动核对完成前，请暂时松开键鼠")
    private let panel = TestCard(
        contentRect: CGRect(x: 0, y: 0, width: 640, height: 340),
        styleMask: [.borderless], backing: .buffered, defer: false)
    private var step = 0
    private let phrase = "去海边散步 Ocean 27"
    private var monitor: Any?
    private var checks = 0
    init(parent: pid_t, tag: Int64, preview: Bool, marker: String?) {
        self.peer = parent
        self.stamp = tag
        self.preview = preview
        self.marker = marker
        super.init()
    }

    func report(_ token: String) {
        try? FileHandle.standardOutput.write(contentsOf: Data((token + "\n").utf8))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.interactive = !preview
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.backgroundColor = .white
        panel.hasShadow = false
        panel.title = "声帆 · 临时窗口"
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.center()
        let area = panel.contentView!
        func label(_ text: NSTextField, at y: CGFloat, size: CGFloat) {
            text.font = .systemFont(ofSize: size, weight: .medium)
            text.textColor = .labelColor
            text.frame = NSRect(x: 32, y: y, width: 576, height: 37)
            area.addSubview(text)
        }
        label(NSTextField(labelWithString: "声帆  /  临时测试窗口"), at: 275, size: 24)
        if preview { message.stringValue = "只检测窗口显示和识别，不会输入" }
        label(message, at: 222, size: 18)
        field.font = .systemFont(ofSize: 23, weight: .medium)
        field.backgroundColor = NSColor(calibratedRed: 0.9, green: 0.95, blue: 1, alpha: 1)
        field.textContainerInset = NSSize(width: 12, height: 18)
        field.isEditable = false
        field.isRichText = false
        field.allowsUndo = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticTextCompletionEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        if preview, let marker { field.string = marker }
        field.delegate = self
        area.addSubview(field)
        func button(_ text: String, x: CGFloat, _ action: Selector) {
            let view = NSButton(title: text, target: self, action: action)
            view.frame = NSRect(x: x, y: 32, width: 216, height: 56)
            view.bezelStyle = .regularSquare
            view.font = .systemFont(ofSize: 22, weight: .medium)
            area.addSubview(view)
        }
        button("开始编辑", x: 32, #selector(edit))
        button("完成记录", x: 392, #selector(finish))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel])
        {
            [weak self] event in
            let accepted = MainActor.assumeIsolated {
                guard let self else { return false }
                guard !self.preview, let cg = event.cgEvent,
                    cg.getIntegerValueField(.eventSourceUserData) == self.stamp,
                    cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(self.peer)
                else {
                    self.report("takeover")
                    self.field.isEditable = false
                    self.step = -1
                    return false
                }
                return true
            }
            return accepted ? event : nil
        }
        if preview {
            panel.orderFrontRegardless()
        } else {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        }
        panel.displayIfNeeded()
        report("window \(panel.windowNumber)")
        Task { @MainActor in
            for _ in 0..<240 {
                try? await Task.sleep(for: .milliseconds(250))
                if getppid() != peer || !panel.isVisible { break }
            }
            NSApp.terminate(nil)
        }
    }

    @objc func edit() {
        guard step == 0 else {
            report("invalid")
            return
        }
        step = 1
        field.isEditable = true
        guard panel.makeFirstResponder(field) else {
            report("invalid")
            return
        }
        message.stringValue = "正在编辑"
        report("editing")
    }
    func textDidChange(_ notification: Notification) {
        guard step == 1, phrase.hasPrefix(field.string) else {
            report("invalid")
            return
        }
        checks += 1
        if field.string == phrase {
            step = 2
            report("typed \(field.string.count)")
        }
    }
    @objc func finish() {
        guard step == 2, field.string == phrase, checks > 0 else {
            report("invalid")
            return
        }
        field.isEditable = false
        panel.makeFirstResponder(nil)
        step = 3
        message.stringValue = "核对成功。窗口将自动关闭。"
        report("complete")
    }
}

@main private enum Entry {
    @MainActor static func main() {
        let args = CommandLine.arguments
        // Only these three labels can appear in a read-only relay. The
        // launcher cannot supply arbitrary text, a target or a command.
        let cards = ["morning": "晨跑计划 2749", "book": "阅读笔记 8253", "camp": "露营清单 6637"]
        guard args.count == 4, let parent = pid_t(args[1]), parent > 1, parent == getppid(),
            let stamp = Int64(args[2]), stamp > 0, ["view", "test"].contains(args[3]) || cards[args[3]] != nil,
            let source = NSRunningApplication(processIdentifier: parent)?.executableURL,
            source.lastPathComponent == "VoxSail"
        else { exit(2) }
        let application = NSApplication.shared
        let peek = args[3] != "test"
        application.setActivationPolicy(peek ? .accessory : .regular)
        let delegate = CardDelegate(parent: parent, tag: stamp, preview: peek, marker: cards[args[3]])
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
