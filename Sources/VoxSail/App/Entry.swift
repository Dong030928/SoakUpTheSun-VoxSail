import AppKit
import MacBridge
import SailCore
import SwiftUI

@main enum Entry {
    @MainActor static func main() {
        TextVision.prepareForLaunch()
        let arguments = CommandLine.arguments
        let liveProbe = arguments.dropFirst().elementsEqual(["--check-openai-live", "--confirm-api-usage"])
        if let result = OfflinePlan.dispatch(arguments) { exit(result) }
        let app = NSApplication.shared
        if liveProbe || arguments.contains("--render-ui")
            || arguments.contains("--check-media") || arguments.contains("--check")
            || arguments.contains("--test-microphone")
            || arguments.contains("--inspect-trial")
        {
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                do {
                    if liveProbe {
                        let renderer = ImageRenderer(content: IconArt().frame(width:320,height:320))
                        guard let cg = renderer.cgImage else { throw SailError("合成图像生成失败。") }
                        let image = try cg.jpeg(maxSide:320)
                        let key = try await Secrets().get(CloudEndpoint.shared)
                        guard !key.isEmpty else { throw SailError("尚未保存 OpenAI 密钥。") }
                        print(try await MediaCheck.checkOpenAI(jpeg:image,key:key))
                    } else if arguments.contains("--check") {
                        DeviceReport.run()
                    } else if arguments.contains("--inspect-trial") {
                        _ = await TextVision.warmUp().value
                        if arguments.contains("--relay") {
                            let report = try await InterappTrial.inspectRelay()
                            print("✓ 只读接力 · \(report)")
                        } else {
                            let r = try await InterappTrial.inspect()
                            print("✓ 分离进程 · 单窗口捕获 \(r.frames) 帧 · 两处按钮坐标已核对 · 输入 \(r.clicks+r.letters) 次")
                        }
                    } else if arguments.contains("--test-microphone") {
                        try await DeviceReport.meter()
                    } else if arguments.contains("--check-media") {
                        let renderer = ImageRenderer(content: IconArt().frame(width: 320, height: 320))
                        guard let cg = renderer.cgImage else { throw SailError("测试图像未生成") }
                        try await MediaCheck.run(jpeg: cg.jpeg(maxSide: 320))
                        print("✓ WebRTC 本机通道    Opus · H.264 · DataChannel    本地协商、合成应答、静音和画面、仅音频与拒绝视频均通过")
                    } else if let i = arguments.firstIndex(of: "--render-ui"), arguments.indices.contains(i + 1) {
                        let output = URL(fileURLWithPath: arguments[i + 1], isDirectory: true)
                        try await Rendering.run(output, iconOnly: arguments.contains("--icon-only"))
                    } else {
                        throw SailError("请提供预览输出目录。")
                    }
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data(("自检失败  " + error.localizedDescription + "\n").utf8))
                    exit(EXIT_FAILURE)
                }
            }
            app.run()
            return
        }
        app.setActivationPolicy(.regular)
        let delegate = MainDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class MainDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var studio: Studio!
    private var dashboard: NSWindow!
    private var panels: Panels!
    private var item: NSStatusItem?
    private var escape = DoubleEscape()
    private var localKeys: Any?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        studio = Studio()
        TextVision.warmUp()
        if CommandLine.arguments.contains("--devices") { studio.destination = .access }
        if CommandLine.arguments.contains("--live") { studio.destination = .live }
        createMainMenu()
        createWindow()
        panels = Panels(studio)
        studio.uiRefresh = { [weak self] in
            guard let self, !quitting else { return }
            panels.update()
            renderItem()
        }
        studio.bringWindow = { [weak self] in self?.show() }
        studio.dismissWindow = { [weak self] in self?.hide() }
        studio.endEditing = { [weak self] in self?.dashboard.makeFirstResponder(nil) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(lockDesktop), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(
            self, selector: #selector(lockDesktop), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(
            self, selector: #selector(lockDesktop), name: NSWorkspace.screensDidSleepNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenLayout), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let time = event.timestamp
            let repeated = event.isARepeat
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if self.escape.register(at: time, repeated: repeated) {
                    self.studio.stopLiveTask(clearMarks:true)
                    return true
                }
                if self.studio.editingMarks {
                    self.studio.editingMarks = false
                    self.studio.refresh()
                    return true
                }
                return false
            }
            return consumed ? nil : event
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item?.menu = menu
        studio.registerKeys()
        show()
        renderItem()
    }
    private func createWindow() {
        let root = NSHostingView(rootView: Dashboard(studio: studio))
        root.sizingOptions = []
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let w = min(1110, visible.width - 32)
        let h = min(775, visible.height - 38)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .resizable, .miniaturizable, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "声帆"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isMovableByWindowBackground = false
        window.isRestorable = false
        window.contentView = root
        window.contentMinSize = NSSize(width: 960, height: 650)
        window.center()
        window.setFrameAutosaveName("VoxSailDashboard")
        dashboard = window
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let studio { studio.open(studio.call.operating && studio.call.active ? .live : studio.destination) }
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        studio?.access.refresh()
        studio?.hub.meter.refresh()
    }
    func applicationWillResignActive(_ notification: Notification) {
        if studio?.micCheck.active == true { studio?.micCheck.cancel() }
    }
    func applicationWillHide(_ notification: Notification) {
        guard let studio else { return }
        studio.stop()
        studio.windowClosed()
    }
    func applicationDidUnhide(_ notification: Notification) {
        guard let studio, let dashboard else { return }
        studio.dashboardVisible = dashboard.isVisible && !dashboard.isMiniaturized
        studio.refresh()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == dashboard {
            hide()
            return false
        }
        return true
    }
    func windowDidMiniaturize(_ notification: Notification) { studio.windowClosed() }
    func windowDidDeminiaturize(_ notification: Notification) {
        studio.dashboardVisible = true
        if studio.nav.running { studio.nav.pause("实时对话已打开，任务暂停。") }
        studio.refresh()
    }
    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        if let localKeys { NSEvent.removeMonitor(localKeys) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        studio?.terminate()
        panels?.closeAll()
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }

    @objc private func activated(_ event: Notification) {
        guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier, app.activationPolicy == .regular
        else { return }
        studio.call.stopIfProtected(app.bundleIdentifier ?? "")
        studio.desk?.previous = app
    }
    @objc private func screenLayout() {
        studio.refreshMonitors()
        studio.refresh()
    }
    @objc private func lockDesktop() {
        studio.stop()
        studio.nav.forgetPictures()
        studio.nav.forgetSession()
    }
    private func show() {
        studio.dashboardVisible = true
        if dashboard.isMiniaturized { dashboard.deminiaturize(nil) }
        dashboard.makeKeyAndOrderFront(nil)
        NSApp.activate()
        studio.refresh()
    }
    private func hide() {
        dashboard.orderOut(nil)
        studio.windowClosed()
    }

    private func renderItem() {
        let name =
            studio.call.active
            ? "record.circle.fill"
            : studio.voice.live ? "mic.fill" : studio.nav.running ? "waveform.circle.fill" : "sailboat.fill"
        item?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "声帆")
        item?.button?.image?.isTemplate = true
        item?.button?.toolTip =
            "声帆 · "
            + (studio.call.active
                ? studio.call.notice : studio.voice.live ? studio.voice.message : studio.nav.phase.title)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === item?.menu else { return }
        menu.removeAllItems()
        let title = NSMenuItem(
            title: "声帆   ·   "
                + (studio.call.active
                    ? studio.call.notice : studio.voice.live ? studio.voice.message : studio.nav.phase.title),
            action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        func line(_ label: String, _ command: Selector, _ purpose: ShortcutPurpose? = nil) {
            let key = purpose.map { studio.key($0) }
            let suffix = key.map({ $0 == "未启用" ? "" : "     " + $0 }) ?? ""
            let row = menu.addItem(withTitle: label + suffix, action: command, keyEquivalent: "")
            row.target = self
        }
        line("打开实时对话", #selector(home))
        if studio.call.active {
            line(studio.call.operating ? "结束实时对话" : "停止画面与录音共享", #selector(endCall))
            if !studio.call.draft.isEmpty && (!studio.call.operating || studio.assistsLocally) {
                line("结束并转为指令", #selector(compose), .composer)
            }
        } else {
            line("浮动输入框", #selector(compose), .composer)
            line(studio.voice.live ? "关闭麦克风" : "说一条指令", #selector(talk))
            line(studio.voice.continuous ? "结束连续聆听" : "开始连续聆听", #selector(always), .continuous)
        }
        menu.addItem(.separator())
        let current = studio.activeNav
        if !studio.call.active && (current.phase == .approval || current.phase == .guiding) { line("确认当前一步", #selector(approve), .approve) }
        if !studio.call.active && current.phase.active { line(current.phase == .paused ? "继续" : "暂停", #selector(pause)) }
        if !current.ink.visible.isEmpty {
            if !current.rehearsal { line("调整标注", #selector(marks)) }
            line("清除标注", #selector(erase))
        }
        line("立即停止", #selector(stop), .stop)
        menu.addItem(.separator())
        line("系统权限", #selector(privacy))
        line("设置…", #selector(settings))
        line("退出声帆", #selector(quit))
    }
    private func createMainMenu() {
        let root = NSMenu()
        func category(_ name: String) -> NSMenu {
            let top = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: name)
            top.submenu = menu
            root.addItem(top)
            return menu
        }
        let app = category("声帆")
        app.addItem(
            withTitle: "关于声帆", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "设置…", action: #selector(settings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "隐藏声帆", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出声帆", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let action = category("任务")
        action.addItem(withTitle: "打开实时对话", action: #selector(home), keyEquivalent: "n").target = self
        action.addItem(withTitle: "立即停止", action: #selector(stop), keyEquivalent: ".").target = self
        let edit = category("编辑")
        for (name, selector, key) in [
            ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
            ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let window = category("窗口")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = window
        NSApp.mainMenu = root
    }
    @objc private func endCall() { studio.call.stop() }
    @objc private func home() { studio.open(.live) }
    @objc private func settings() { studio.open(.voice) }
    @objc private func privacy() { studio.open(.access) }
    @objc private func live() { studio.open(.live) }
    @objc private func talk() { if studio.voice.live { studio.voice.cancel() } else { studio.startVoice(.sentence) } }
    @objc private func always() { studio.shortcut(.continuous, down: true) }
    @objc private func stop() { studio.stop() }
    @objc private func compose() { studio.toggleComposer() }
    @objc private func approve() { studio.shortcut(.approve, down: true) }
    @objc private func erase() { studio.activeNav.clearInk() }
    @objc private func marks() {
        studio.editingMarks = true
        studio.refresh()
    }
    @objc private func pause() {
        let current = studio.activeNav
        if current.phase == .paused && !current.awaitingSpeechRevision { current.resume() }
        else if studio.call.operating && studio.assistsLocally { studio.pauseLiveTask() }
        else { current.pause() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
