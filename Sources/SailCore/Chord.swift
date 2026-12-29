import Foundation

/// Canonical names describe physical keys on a Mac keyboard. Text goes through Unicode, never this table.
public struct Chord: Hashable, Sendable {
    public enum Modifier: String, Sendable, CaseIterable {
        case control, option, shift, command
        public var glyph: String {
            switch self {
            case .command: return "⌘"
            case .control: return "⌃"
            case .shift: return "⇧"
            case .option: return "⌥"
            }
        }
    }
    public let modifiers: [Modifier]
    public let key: String
    public var description: String { (modifiers.map(\.rawValue) + [key]).joined(separator: "+") }
    public var display: String {
        modifiers.map(\.glyph).joined() + (Self.symbols[key] ?? key.uppercased())
    }
    public static let symbols = [
        "return": "↩", "delete": "⌫", "forwarddelete": "⌦", "up": "↑", "left": "←", "right": "→", "down": "↓",
        "escape": "Esc", "tab": "⇥", "space": "空格", "comma": ",", "period": ".", "minus": "−", "equal": "=",
        "slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'", "leftbracket": "[", "rightbracket": "]",
        "grave": "\u{60}",
    ]
    public static let namedKeys = Set(symbols.keys).union(["home", "end", "pageup", "pagedown"]).union(
        (1...12).map { "f\($0)" })
    public static let characters = "abcdefghijklmnopqrstuvwxyz0123456789"
    public init(_ raw: String) throws {
        let aliases = [
            "cmd": "command", "ctrl": "control", "alt": "option", "enter": "return", "esc": "escape",
            "backspace": "delete", "spacebar": "space", "方向左": "left", "方向右": "right", "回车": "return", "空格": "space",
            "换行": "return", "回车键": "return", "删除键": "delete", "上": "up", "下": "down", "左": "left", "右": "right",
            "退出": "escape",
        ]
        var s = raw.normalized.replacingOccurrences(of: "加号", with: "+")
        for modifier in Modifier.allCases {
            s = s.replacingOccurrences(of: modifier.glyph, with: modifier.rawValue + "+")
        }
        for token in ["加", "＋", "-加-"] where s.contains(token) { s = s.replacingOccurrences(of: token, with: "+") }
        for token in ["command", "control", "option", "shift", "cmd", "ctrl", "alt"] {
            if s.hasPrefix(token) && s.count > token.count && !s.hasPrefix(token + "+") {
                s = token + "+" + s.dropFirst(token.count)
            }
        }
        let parts = s.components(separatedBy: "+").map { part in
            aliases[part] ?? Self.symbols.first(where: { $1.lowercased() == part })?.key ?? part
        }
        guard let k = parts.last, Self.namedKeys.contains(k) || (k.count == 1 && Self.characters.contains(k)) else {
            throw SailError("未识别的按键。试试 ⌘F、回车或 Command+Shift+N。")
        }
        let mods = parts.dropLast().compactMap { Modifier(rawValue: $0) }
        guard mods.count == parts.count - 1, Set(mods).count == mods.count else { throw SailError("请检查快捷键中的修饰键。") }
        self.modifiers = Modifier.allCases.filter(mods.contains)
        self.key = k
    }
}
