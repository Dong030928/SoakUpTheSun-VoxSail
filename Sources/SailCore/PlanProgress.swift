import Foundation

/// A stream can only report a title and passive graphics. The navigation layer
/// cannot obtain, queue or approve an action from this value.
public struct PlanProgress: Sendable, Equatable, ExpressibleByStringLiteral {
    public var headline: String
    public private(set) var pins: [Pin]
    /// A passive cue only. This type intentionally has no instruction or action.
    public private(set) var marker: Spot?
    // Set only by the passive decoder. A title or byte count alone is
    // insufficient to choose a winner between parallel model requests.
    private(set) var isSketch = false

    /// A private-channel sketch contains only a tentative drawing or reply.
    /// It cannot provide an action, a completed answer or a conversation ID.
    public static func sketch(_ envelope: Data) -> PlanProgress? {
        guard envelope.count <= 48_000, (try? PlanSyntax.check(envelope)) != nil,
              let object = try? JSONSerialization.jsonObject(with:envelope) as? [String:Any],
              object.count == 1, let row = object["sketch"] as? [String:Any],
              Set(row.keys) == ["steps","after"],
              let data = try? JSONSerialization.data(withJSONObject:row) else { return nil }
        return drawing(data)
    }

    fileprivate static func drawing(_ data: Data) -> PlanProgress? {
        guard data.count <= 48_000, let plan = try? PlanDecoder.decode(String(decoding:data,as:UTF8.self)),
              !plan.sequence, plan.after == .guide || plan.after == .complete else { return nil }
        var pins = [Pin]()
        var headline = plan.title ?? "正在标注"
        for entry in plan.instructions {
            guard case .direct(let item) = entry, !item.needsPermission else { return nil }
            switch item.action {
            case .paint(let batch,let replace,_):
                if replace { pins.removeAll() }
                for pin in batch {
                    pins.removeAll { $0.id == pin.id }
                    pins.append(pin)
                    guard pins.count <= 24 else { return nil }
                }
            case .answer(let answer):
                headline = answer
                if let pin = item.replyPin {
                    guard !pins.contains(where:{ $0.id == pin.id }), pins.count < 24 else { return nil }
                    pins.append(pin)
                }
            default: return nil
            }
        }
        var progress = PlanProgress(headline,pins:pins)
        progress.isSketch = true
        return progress
    }
    fileprivate static func drafts(_ rows:[String]) -> PlanProgress {
        var combined = PlanProgress("正在标注")
        for draft in rows {
            let current = DraftGraphics.growing(draft) ?? PlanProgress("正在标注",pins:DraftGraphics.read(draft))
            if current.isSketch { combined.headline = current.headline; combined.isSketch = true }
            combined.pins.append(contentsOf:current.pins.prefix(24-combined.pins.count))
        }
        return combined
    }
    public init(stringLiteral value: String) { self.init(value) }
    public init(_ headline: String, pins: [Pin] = [], marker: Spot? = nil) {
        self.marker = marker?.valid == true && pins.isEmpty ? marker : nil
        self.headline = String(headline.prefix(120))
        self.pins = Array(pins.prefix(24))
    }
}

extension ReplyAccumulator {
    public var progress: PlanProgress {
        if hasDrawing { return PlanProgress.drafts(drawingPrefixes) }
        if let sketch = DraftGraphics.growing(text) { return sketch }
        return PlanProgress(preview, pins: DraftGraphics.read(text), marker: DraftGraphics.leadingPoint(text))
    }
}

/// Find the last completely delimited object in the expected array. Brackets
/// inside JSON strings are inert. Finish only the array/object containers in
/// a temporary copy, then validate every mark with the ordinary plan decoder.
/// No step from this reconstruction can enter the instruction queue.
enum DraftGraphics {
    /// Extract ONLY the position of the first ordinary click or scroll. A complete
    /// step object must precede the cut. Text, incomplete numbers and extra fields
    /// must not produce a preview. The final plan is decoded independently.
    static func leadingPoint(_ text: String) -> Spot? {
        guard text.utf8.count <= 100_000, text.contains("\"steps\"") else { return nil }
        let bytes = Array(text.utf8.prefix(2400))
        var stack = [UInt8]()
        var quoted = false
        var escape = false
        for (i, b) in bytes.enumerated() {
            if quoted {
                if escape { escape = false } else if b == 92 { escape = true } else if b == 34 { quoted = false }
                continue
            }
            switch b {
            case 34: quoted = true
            case 91: stack.append(93)
            case 123: stack.append(125)
            case 93, 125:
                guard stack.popLast() == b else { return nil }
                if b == 125, stack == [125, 93] {
                    var prefix = Data(bytes.prefix(i + 1))
                    prefix.append(contentsOf: [93, 125])
                    guard (try? PlanSyntax.check(prefix)) != nil,
                        let root = try? JSONSerialization.jsonObject(with: prefix) as? [String: Any],
                        Set(root.keys).isSubset(of: ["steps", "memo", "title", "after", "sequence"]),
                        root["after"] == nil || root["after"] as? String == "observe",
                        let steps = root["steps"] as? [[String: Any]], steps.count == 1,
                        let data = try? JSONSerialization.data(withJSONObject: ["steps": steps, "after": "observe"]),
                        let batch = try? PlanDecoder.decode(String(decoding: data, as: UTF8.self)),
                        case .direct(let item) = batch.instructions.first
                    else { return nil }
                    switch item.action {
                    case .click(let p, .single), .scroll(_, let p?): return p
                    default: return nil
                    }
                }
            default: break
            }
            if stack.count > 10 { return nil }
        }
        return nil
    }
    /// Temporarily finish just a text value or an array of complete points.
    /// The copy goes to the overlay decoder only. Never invent the end of
    /// a number, a key name, an escape or a split Unicode scalar.
    static func growing(_ text: String) -> PlanProgress? {
        guard text.utf8.count <= 47_960, text.contains("\"pins\"") || text.contains("\"finding\"") || text.contains("\"say\"") || text.contains("\"point_out\"") else { return nil }
        let bytes = Array(text.utf8)
        var stack = [UInt8]()
        var quote: Int?
        var escaped = false, inText = false, textKey = false
        var previous: UInt8?
        for (i,b) in bytes.enumerated() {
            if let start = quote {
                if escaped { escaped = false }
                else if b == 92 { escaped = true }
                else if b == 34 {
                    quote = nil
                    textKey = i - start == 5 && bytes[(start+1)..<i].elementsEqual("text".utf8)
                    previous = b
                }
                continue
            }
            if PlanSyntax.whitespace(b) { continue }
            switch b {
            case 34:
                inText = previous == 58 && textKey
                quote = i
            case 91: stack.append(93)
            case 123: stack.append(125)
            case 93,125:
                guard stack.popLast() == b else { return nil }
            case 58: break
            default: textKey = false
            }
            guard stack.count <= 14 else { return nil }
            previous = b
        }
        var sample = Data(bytes)
        if let start = quote {
            guard inText, !escaped, start + 1 < bytes.count,
                  stack == [125,93,125] || stack == [125,93,125,93,125] else { return nil }
            sample.append(34)
        } else if previous == 93, stack == [125,93,125,93,125,93] {
            // Only path can contain a list of points inside a pin. The
            // decoder checks shape, coordinates and the two-point minimum.
        } else if !(previous == 34 && inText || previous == 125 || previous == 93) {
            return nil
        }
        sample.append(contentsOf:stack.reversed())
        if text.hasPrefix(#"{"after":"complete","steps":[{"op":"finding","#) {
            guard (try? PlanSyntax.check(sample)) != nil,
                  let root = try? JSONSerialization.jsonObject(with:sample) as? [String:Any],
                  let rows = root["steps"] as? [[String:Any]], rows.count == 1,
                  var row = rows.first else { return nil }
            row.removeValue(forKey:"op")
            row.removeValue(forKey:"finished")
            guard let body = try? PlannerTools.plan("reply",arguments:ToolAssembly.json(row)) else { return nil }
            return PlanProgress.drawing(Data(body.utf8))
        }
        return PlanProgress.drawing(sample)
    }
    static func read(_ text: String) -> [Pin] {
        guard text.utf8.count <= 100_000, text.contains("\"pins\"") else { return [] }
        let bytes = Array(text.utf8)
        var expecting = [UInt8]()
        var quoted = false
        var escape = false
        var end = 0
        var closures = [UInt8]()
        for (i, byte) in bytes.enumerated() {
            if quoted {
                if escape { escape = false } else if byte == 92 { escape = true } else if byte == 34 { quoted = false }
                continue
            }
            switch byte {
            case 34: quoted = true
            case 91: expecting.append(93)
            case 123: expecting.append(125)
            case 93, 125:
                guard expecting.popLast() == byte else { return [] }
                // {...,"steps":[{...,"pins":[{...}
                if byte == 125 && (expecting == [125, 93, 125, 93] || expecting == [125, 93]) {
                    end = i + 1
                    closures = Array(expecting.reversed())
                }
            default: break
            }
            guard expecting.count <= 14 else { return [] }
        }
        guard end > 0 else { return [] }
        var sample = Data(bytes.prefix(end))
        sample.append(contentsOf: closures)
        guard (try? PlanSyntax.check(sample)) != nil,
            let object = try? JSONSerialization.jsonObject(with: sample) as? [String: Any],
            Set(object.keys).isSubset(of:["steps","after","sequence","title","memo"]),
            object["sequence"] as? Bool != true,
            let steps = object["steps"] as? [[String: Any]], (1...12).contains(steps.count),
            steps.allSatisfy({ $0["op"] as? String == "mark" })
        else { return [] }
        let packet: [String: Any] = ["steps": steps, "after": "guide"]
        guard let data = try? JSONSerialization.data(withJSONObject: packet),
            let plan = try? PlanDecoder.decode(String(decoding: data, as: UTF8.self))
        else { return [] }
        var result = [Pin]()
        for instruction in plan.instructions {
            guard case .direct(let item) = instruction, case .paint(let pins, let replace, _) = item.action else {
                return []
            }
            if replace { result = [] }
            for pin in pins {
                result.removeAll { $0.id == pin.id }
                result.append(pin)
                if result.count > 24 { return [] }
            }
        }
        return result
    }
}
