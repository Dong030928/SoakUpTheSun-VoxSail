import Foundation

/// Ephemeral ordering for one driver call. A speech admission can refer to
/// its ID while the driver is suspended. Only a successful return can attach
/// evidence for an independently requested repeat. No pixels or transcript.
struct SpeechDispatch {
    let id = UUID()
    let began = ProcessInfo.processInfo.systemUptime
    let task: UUID
    let worker: UUID
    let turn: Int?
    let step: Int
    var receipt: NavigationReceipt?

    func precedes(_ next: Int?, task: UUID, worker: UUID) -> Bool {
        guard let turn, let next else { return false }
        return self.task == task && self.worker == worker && turn < next
    }

    struct NavigationReceipt {
        private let action: SailAction
        private let display: Monitor
        private let focus: Focus
        private let bounds: CGRect?
        private let page: Int?

        init?(_ item: PlanItem, in scene: Snapshot) {
            guard !scene.focus.secure, !scene.focus.isDesktop, scene.focus.window != 0,
                  scene.focus.process > 0, !Boundary.restricted(scene.focus.bundle),
                  !item.needsPermission, !Boundary.sensitive(item.reason),
                  item.target == nil, item.replyPin == nil else { return nil }
            switch item.action {
            case .scroll(let lines, let point):
                guard let location = point ?? scene.mouse, lines != 0 else { return nil }
                action = .scroll(lines, location)
            case .key(let key):
                guard BrowserNavigation.supports(scene.focus.bundle),
                      [BrowserNavigation.next.shortcut, BrowserNavigation.previous.shortcut].contains(key.description)
                else { return nil }
                action = item.action
            default: return nil
            }
            display = scene.monitor
            focus = scene.focus
            bounds = scene.windowBounds
            page = scene.browserTitleID
        }

        func matches(_ item: PlanItem, in scene: Snapshot) -> Bool {
            guard let candidate = Self(item, in: scene), candidate.action == action,
                  display == candidate.display, focus == candidate.focus, bounds == candidate.bounds else { return false }
            if case .scroll = action { return candidate.page == page }
            return true
        }
    }
}
