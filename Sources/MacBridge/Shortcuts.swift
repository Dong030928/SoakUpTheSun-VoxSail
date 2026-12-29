import AppKit
import Carbon.HIToolbox
import SailCore

public enum ShortcutPurpose: Int, CaseIterable, Sendable, Identifiable {
    case talk = 1
    case continuous, composer, approve, stop
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .talk: return "按住说话"
        case .continuous: return "连续聆听开关"
        case .composer: return "浮动输入框"
        case .approve: return "确认当前一步"
        case .stop: return "立即停止"
        }
    }
    public var base: String {
        switch self {
        case .talk: return "space"
        case .continuous: return "s"
        case .composer: return "k"
        case .approve: return "return"
        case .stop: return "period"
        }
    }
}

public enum ShortcutFamily: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard, extended, function
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .standard: return "⌃⌥ 组合"
        case .extended: return "⌃⌥⇧ 组合"
        case .function: return "功能键 F6 – F10"
        }
    }
    public func chord(_ purpose: ShortcutPurpose) -> Chord {
        let name: String
        switch self {
        case .standard: name = "ctrl+option+" + purpose.base
        case .extended: name = "ctrl+option+shift+" + purpose.base
        case .function: name = "f\(5+purpose.rawValue)"
        }
        return try! Chord(name)
    }
    public var all: Set<Chord> { Set(ShortcutPurpose.allCases.map(chord)) }
}

@MainActor public final class ShortcutManager {
    public var action: ((ShortcutPurpose, Bool) -> Void)?
    public private(set) var conflicts = [ShortcutPurpose]()
    private var installed: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var down = Set<ShortcutPurpose>()
    private static let signature: OSType = 0x5653_5831

    public init() {}
    public func install(_ family: ShortcutFamily) {
        uninstall()
        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let result = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let err = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard err == noErr, key.signature == 0x5653_5831, let purpose = ShortcutPurpose(rawValue: Int(key.id))
                else { return OSStatus(eventNotHandledErr) }
                let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let object = Unmanaged<ShortcutManager>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { object.dispatch(purpose, isDown) }
                return noErr
            }, specs.count, specs, context, &handler)
        guard result == noErr else {
            conflicts = ShortcutPurpose.allCases
            return
        }
        for purpose in ShortcutPurpose.allCases {
            let key = family.chord(purpose)
            guard let code = KeyboardLayout.letters[key.key] else {
                conflicts.append(purpose)
                continue
            }
            var reference: EventHotKeyRef?
            let codeID = EventHotKeyID(signature: Self.signature, id: UInt32(purpose.rawValue))
            let error = RegisterEventHotKey(
                UInt32(code), KeyboardLayout.carbon(key.modifiers), codeID, GetApplicationEventTarget(), 0, &reference)
            if error == noErr, let reference { installed.append(reference) } else { conflicts.append(purpose) }
        }
    }
    public func uninstall() {
        for ref in installed { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        installed.removeAll()
        conflicts.removeAll()
        down.removeAll()
    }
    private func dispatch(_ purpose: ShortcutPurpose, _ pressed: Bool) {
        if pressed {
            if down.insert(purpose).inserted { action?(purpose, true) }
        } else if down.remove(purpose) != nil {
            action?(purpose, false)
        }
    }
}

public struct DoubleEscape: Sendable {
    private var last: TimeInterval?
    public init() {}
    public mutating func register(at moment: TimeInterval, repeated: Bool) -> Bool {
        if repeated { return false }
        if let t = last, moment - t >= 0.04, moment - t <= 1.0 {
            last = nil
            return true
        }
        last = moment
        return false
    }
}

/// The global observer is installed only while it is needed. It emits event categories and
/// pointer coordinates for teaching. No typed characters are fetched or recorded.
@MainActor public final class HumanInput {
    public var stop: (() -> Void)?
    public var touch: ((InputTouch) -> Void)?
    public var family: ShortcutFamily = .standard
    public var usesPanel: ((CGPoint) -> Bool)?
    private var global: Any?
    private var escape = DoubleEscape()
    public var watching: Bool { global != nil && SystemView.canListen() }
    public init() {}

    public func start() {
        guard global == nil, SystemView.canListen() else { return }
        global = NSEvent.addGlobalMonitorForEvents(matching: [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged,
        ]) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
        }
    }
    public func end() {
        if let global { NSEvent.removeMonitor(global) }
        global = nil
        escape = DoubleEscape()
    }
    private func observe(_ event: NSEvent) {
        guard let cg = event.cgEvent, !EventMark.isOurOwn(cg) else { return }
        if cg.getIntegerValueField(.eventSourceUnixProcessID) == Int64(SystemView.thisPID) { return }
        switch event.type {
        case .keyDown:
            let code = event.keyCode
            if code == 53 && escape.register(at: event.timestamp, repeated: event.isARepeat) {
                stop?()
                return
            }
            let flags = cg.flags.intersection([.maskControl, .maskCommand, .maskAlternate, .maskShift])
            if family.all.contains(where: { key in
                guard KeyboardLayout.letters[key.key] == code else { return false }
                let mods = key.modifiers.map { KeyboardLayout.physical($0).1 }.reduce(CGEventFlags()) { $0.union($1) }
                return flags == mods
            }) {
                return
            }
            touch?(.key)
        case .scrollWheel: touch?(.scroll)
        default:
            guard usesPanel?(cg.location) != true else { return }
            touch?(.tap(cg.location))
        }
    }
}
