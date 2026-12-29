import MacBridge
import SailCore
import SwiftUI

/// Renders only views in a separate, synthetic Studio. This code path does not install
/// shortcuts, open the Keychain, start an audio device or obtain pixels from the display.
@MainActor enum Rendering {
    static func run(_ output: URL, iconOnly: Bool) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        if CommandLine.arguments.contains("--live-only") {
            let dock = VStack(alignment: .leading, spacing: 7) {
                CallSummary(level: 0.4, sharing: true, mode: "自动操作", watching: true, time: "已通话 00:34",
                            reply: "", warning: false, pause: {}, stop: {}, edit: {}, cancelTask: {})
            }.padding(.horizontal, 14).padding(.vertical, 10).frame(width: FloatKind.live.width)
                .foregroundStyle(Color.heading).font(.system(size: 13)).card(corner: 17, fill: .paper, line: Color.tide.opacity(0.21))
            let size = NSHostingView(rootView: dock).fittingSize
            guard size.height < 90 else { throw SailError("通话浮窗未收起任务详情。") }
            try await save(dock, size: size, url: output.appendingPathComponent("dock.png"), dark: true)
            let studio = Studio(preview: true)
            studio.dashboardVisible = true
            studio.destination = .live
            studio.preferences.privateOptions = DuplexOptions(screen: studio.monitors.first?.id)
            try await save(Dashboard(studio: studio), size: CGSize(width: 960, height: 650),
                           url: output.appendingPathComponent("live-compact.png"), dark: true)
            studio.preferences.model = LivePlannerAPI.settings()
            try await save(Dashboard(studio: studio), size: CGSize(width: 1110, height: 775),
                           url: output.appendingPathComponent("live.png"))
            studio.destination = .model
            try await save(Dashboard(studio:studio),size:CGSize(width:960,height:650),url:output.appendingPathComponent("api.png"),dark:true)
            return
        }
        let folder = output.appendingPathComponent("VoxSail.iconset")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for length in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = CGFloat(length * scale)
                let renderer = ImageRenderer(content: IconArt().frame(width: pixels, height: pixels))
                guard let image = renderer.cgImage else { throw SailError("无法绘制图标。") }
                let rep = NSBitmapImageRep(cgImage: image)
                let name = "icon_\(length)x\(length)" + (scale == 1 ? "" : "@2x") + ".png"
                try write(rep, folder.appendingPathComponent(name))
            }
        }
        if iconOnly { return }
        let s = Studio(preview: true)
        s.dashboardVisible = true
        func page(
            _ destination: Destination, _ name: String, width: CGFloat = 1110, height: CGFloat = 775, dark: Bool = false
        ) async throws {
            s.destination = destination
            try await save(
                Dashboard(studio: s), size: CGSize(width: width, height: height),
                url: output.appendingPathComponent(name + ".png"), dark: dark)
        }
        try await page(.home, "home")
        try await page(.home, "compact", width: 960, height: 650)
        try await page(.home, "dark", dark: true)
        try await page(.practice, "practice")
        s.setRelay(true)
        let demo = s.relay
        try await page(.practice, "relay-start", width: 960, height: 650)
        for i in 0..<3 {
            demo.begin(i)
            try await settle(demo.nav, .approval)
        }
        try await page(.practice, "relay")
        try await page(.practice, "relay-compact", width: 960, height: 650, dark: true)
        guard let slotA = demo.parked(0), let slotB = demo.parked(1) else { throw SailError("练习暂存记录缺失。") }
        try demo.nav.nameTask(slotA.id, "行程")
        try demo.nav.nameTask(slotB.id, "采购")
        s.returnPhrase = "返回名为采购的任务"
        try await page(.practice, "relay-names")
        func saveCard(_ expected: Int) async throws {
            guard demo.current == expected, let id = demo.nav.checkpoint?.id else {
                throw SailError("切换任务时定位的卡片有误。")
            }
            demo.confirm(id)
            try await settle(demo.nav, .finished)
        }
        try await saveCard(2)
        s.voice.deliver?(Utterance("回到最初的任务"), .sentence)
        try await settle(demo.nav, .approval)
        try await saveCard(0)
        s.returnPhrase = "返回名为采购的任务"
        s.recallCard()
        try await settle(demo.nav, .approval)
        try await saveCard(1)
        guard demo.path == ["A", "B", "C", "A", "B"], demo.complete, demo.nav.parked.isEmpty else {
            throw SailError("接力练习存在遗漏或重复写入。")
        }
        try await page(.practice, "relay-complete")
        s.setRelay(false)
        s.chooseLesson(PracticeLesson.all[3])
        s.runExercise(reset: true)
        try await settle(s.training, .finished)
        try await page(.practice, "practice-mark")
        s.chooseLesson(PracticeLesson.all[1])
        s.runExercise(reset: true)
        try await settle(s.training, .guiding)
        try await page(.practice, "practice-guide")
        for label in ["出海清单", "星标此篇", "返回"] {
            let old = s.training.checkpoint?.id
            guard s.training.checkpoint?.item.target == label else { throw SailError("练习目标不一致。") }
            s.practiceAction(label)
            for _ in 0..<160 {
                if s.training.checkpoint?.id != old { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await settle(s.training, label == "返回" ? .finished : .guiding)
        }
        guard s.notebook.entries[1].starred else { throw SailError("练习没有星标。") }
        s.chooseLesson(PracticeLesson.all[0])
        s.runExercise(reset: true)
        try await settle(s.training, .finished)
        try await page(.practice, "practice-done")
        s.selectedTrip = s.trips.first?.id
        try await page(.journal, "history")
        try await page(.live, "live")
        try await page(.voice, "voice")
        try await page(.access, "access")
        try await page(.model, "model")
        let previous = s.preferences.model
        s.preferences.model = LivePlannerAPI.settings()
        try await page(.model, "local-model")
        s.preferences.model = previous
        let nav = s.nav
        nav.start("点击「出海清单」", policy: NavigationPolicy(mode: .review))
        try await settle(nav, .approval)
        for kind in [FloatKind.working, .composer] {
            let dock = FloatingDock(studio: s, nav: nav, voice: s.voice, kind: kind)
            try await save(
                dock.frame(width: kind.width + 32, height: 260).background(Color.rail),
                size: CGSize(width: kind.width + 32, height: 260),
                url: output.appendingPathComponent("dock-\(kind).png"))
        }
        nav.parkForReplacement()
        nav.start("点击「新建手记」，输入「周日去看展」", policy: NavigationPolicy(mode: .review))
        try await settle(nav, .approval)
        let first = nav.checkpoint?.id
        nav.accept(id: first)
        for _ in 0..<180 {
            if nav.phase == .approval && nav.checkpoint?.id != first { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await settle(nav, .approval)
        nav.parkForReplacement()
        guard nav.parked.last?.steps == 1 else { throw SailError("暂存步骤未记录。") }
        guard nav.parked.map(\.number) == [1, 2] else { throw SailError("暂存任务没有显示。") }
        s.voice.willListen?()
        let returnWords = Utterance("回到最初的任务")
        guard let row = nav.previewReturn(returnWords.words), row.number == 1,
            s.voice.allowDelivery?(returnWords, .sentence) == true
        else { throw SailError("未正确预览要找回的任务。") }
        try await save(
            ReturnHint(task: row).padding(13).frame(width: 398, height: 72).background(Color.rail),
            size: CGSize(width: 398, height: 72), url: output.appendingPathComponent("return-hint.png"))
        s.draft = returnWords.words
        guard s.typedReturn?.id == row.id, !s.outdatedDraft else { throw SailError("键入的返回指令未对应原任务。") }
        let picker = FloatingDock(studio: s, nav: nav, voice: s.voice, kind: .composer)
        try await save(
            picker.frame(width: 592, height: 260).background(Color.rail), size: CGSize(width: 592, height: 260),
            url: output.appendingPathComponent("dock-return.png"))
        try await page(.home, "resume", height: 942)
        try await page(.home, "resume-compact", width: 960, height: 650, dark: true)
        s.voice.uncertain?([returnWords.words, "返回第二个任务"])
        guard let former = s.voiceReview else { throw SailError("未能保留本次语音核对。") }
        s.voice.uncertain?([returnWords.words, "返回第二个任务"])
        guard let review = s.voiceReview, review.id != former.id else { throw SailError("语音核对未更换。") }
        s.recoverVoice(1, from: former.id)
        guard s.voiceReview?.id == review.id, s.draft == returnWords.words else {
            throw SailError("旧语音核对按钮仍能选中新句。")
        }
        try await page(.home, "voice-review", width: 960, height: 710, dark: false)
        try await save(
            VoiceOptions(studio: s).padding(12).frame(width: 355, height: 178).background(Color.rail),
            size: CGSize(width: 355, height: 178), url: output.appendingPathComponent("voice-options.png"))
        nav.discardTask(row.id)
        guard s.typedReturn == nil, s.outdatedDraft else { throw SailError("旧键盘指令仍指向另一项任务。") }
        s.draft = ""
        s.recoverVoice(0, from: review.id)
        guard s.draft.isEmpty, s.voiceReview == nil, s.notice == Studio.changedTask, nav.parked.count == 1 else {
            throw SailError("旧听写候选被转给了其他任务。")
        }
        s.voice.uncertain?(["返回第二个任务"])
        guard let second = s.voiceReview else { throw SailError("未能建立候选。") }
        s.recoverVoice(0, from: second.id)
        guard s.draft == "返回第二个任务", s.typedReturn?.number == 2, nav.parked.count == 1 else {
            throw SailError("核对后应当只填入指令框。")
        }
        s.draft = ""
        s.chooseTask(row)
        guard s.notice == Studio.changedTask, !s.outdatedDraft else { throw SailError("未拒绝已经失效的任务菜单。") }
        s.notice = ""
        guard s.voice.allowDelivery?(returnWords, .sentence) == false,
            s.voice.allowDelivery?(Utterance("返回第二个任务"), .sentence) == true,
            s.voice.allowDelivery?(returnWords, .dictation) == true, nav.parked.count == 1,
            s.notice == Studio.changedTask
        else { throw SailError("旧语音不能改为切换别的任务。") }
        nav.stop()
        print("Rendered \(output.path)")
    }

    private static func settle(_ nav: Navigator, _ phase: TravelPhase) async throws {
        for _ in 0..<300 {
            if nav.phase == phase { return }
            if nav.phase == .failed { throw SailError(nav.status) }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw SailError("渲染中练习超时 \(nav.status)")
    }
    static func save<V: View>(_ view: V, size: CGSize, url: URL, dark: Bool = false) async throws {
        let rep = try await snapshot(
            view, size: size, dark: dark, settle: url.lastPathComponent.contains("mark") ? 730 : 200)
        try write(rep, url)
    }
    static func snapshot<V: View>(_ view: V, size: CGSize, dark: Bool = false, scale: Int = 1, settle: Int = 60)
        async throws -> NSBitmapImageRep
    {
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(
            rootView: view.environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: size.width, height: size.height, alignment: .topLeading))
        host.sizingOptions = []
        host.frame = frame
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(settle))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw SailError("无法建立位图。") }
        rep.size = size
        host.cacheDisplay(in: frame, to: rep)
        return rep
    }
    static func write(_ rep: NSBitmapImageRep, _ file: URL) throws {
        guard let data = rep.representation(using: .png, properties: [:]) else { throw SailError("无法生成 PNG。") }
        try data.write(to: file, options: .atomic)
    }
}
