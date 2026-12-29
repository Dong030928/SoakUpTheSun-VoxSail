import Foundation

/// Line addresses belong to the offered revision. Empty text does not act as
/// a delete command on the structured editing channel.
public enum CaptionPatch: Hashable, Sendable {
    case whole(String)
    case append(String)
    case insert(before: Int, String)
    case replace(line: Int, String)
    case remove(line: Int)

    private static func rows(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }

    // Older saved actions may still use an implicit one-past-the-end append.
    static func legacy(_ value: String, line: Int?, in original: String) throws -> Self {
        guard let line else { return .whole(value) }
        let count = rows(original).count
        if line == count + 1 && !value.isEmpty { return .append(value) }
        return value.isEmpty ? .remove(line: line) : .replace(line: line, value)
    }

    func applying(to original: String) throws -> String {
        var rows = Self.rows(original)
        func index(_ n: Int) throws -> Int {
            guard n > 0 && n <= rows.count else { throw SailError("这行文字已不存在，请核对标注。") }
            return n - 1
        }
        func content(_ value: String) throws -> [String] {
            guard !value.trimmed.isEmpty else { throw SailError("请输入标注内容，删除一行请使用移除操作。") }
            return Self.rows(value)
        }
        switch self {
        case .whole(let value): rows = Self.rows(value)
        case .append(let value): rows += try content(value)
        case .insert(let line, let value):
            let i = try index(line)
            rows.insert(contentsOf: try content(value), at: i)
        case .replace(let line, let value):
            let i = try index(line)
            rows.replaceSubrange(i...i, with: try content(value))
        case .remove(let line):
            let i = try index(line)
            rows.remove(at: i)
        }
        let result = rows.joined(separator: "\n")
        guard result.count <= 500 else { throw SailError("标注的说明过长。") }
        return result.trimmed.isEmpty ? "" : result
    }
}
