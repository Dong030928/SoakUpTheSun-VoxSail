import CoreGraphics
import Foundation

/// A reader scans Latin words, individual ideographs, and line breaks at
/// different rates. Drawing and reading can overlap. Motion and identical
/// re-issues must not keep a stale result on screen indefinitely.
enum InkReading {
    static func effort(_ text: String) -> TimeInterval {
        var seconds = 0.0, run = 0
        for character in text {
            if character.isASCII && (character.isLetter || character.isNumber) {
                if run.isMultiple(of: 8) { seconds += 0.38 }
                run += 1
                continue
            }
            run = 0
            if character.isNewline { seconds += 0.65 }
            else if character.isPunctuation { seconds += 0.16 }
            else if !character.isWhitespace { seconds += 0.29 }
        }
        return seconds
    }

    static func dwell(_ pin: Pin) -> TimeInterval? {
        guard pin.lifetime != .pinned else { return nil }
        let brief = pin.lifetime == .brief
        let orient: TimeInterval = brief ? 3.5 : 9
        guard !pin.caption.isEmpty else { return orient }
        let scan = effort(pin.caption)
        return orient + min(150, scan + (brief ? 0 : 1.5))
    }
}

/// Measure travel against the active display, so changing scale alone
/// does not change the rhythm. Short sweeps accelerate less than long ones.
/// A cubic Hermite segment carries the previous tip velocity into a new
/// segment and comes to rest at the endpoint without overshooting.
private struct InkStrokeMotion: Equatable, Sendable {
    let start: Double
    let duration: TimeInterval
    private let tangent: Double

    init(length: Double, viewport: CGSize, start: Double = 0, velocity: Double? = nil) {
        self.start = min(1, max(0, start))
        let remaining = (1 - self.start) * length
        let diagonal = hypot(viewport.width, viewport.height)
        guard remaining > 0, diagonal > 0 else { duration = 0; tangent = 0; return }
        let travel = remaining / (remaining + diagonal)
        let lead = velocity == nil ? 0.045 : 0
        let seconds = max(1.0 / 60, lead + 0.38 * sqrt(travel))
        duration = seconds
        tangent = velocity.map { min(3, max(0, $0 * seconds / remaining)) } ?? 0.8
    }

    func fraction(_ age: TimeInterval) -> Double {
        guard duration > 0, age < duration else { return 1 }
        guard age > 0 else { return start }
        let t = age / duration
        let progress = t * (tangent + t * ((3 - 2 * tangent) + (tangent - 2) * t))
        return min(1, start + (1 - start) * progress)
    }

    func velocity(_ age: TimeInterval, length: Double) -> Double {
        guard age >= 0, age < duration else { return 0 }
        let t = age / duration
        return length * (1 - start) / duration * (1 - t) * (tangent + (6 - 3 * tangent) * t)
    }
}

/// Stagger only new strokes, with overlap proportional to each sweep.
/// The remaining budget shrinks as a batch fills the same viewport.
struct InkStagger {
    private var next: TimeInterval = 0
    mutating func schedule(_ item: inout OverlayItem) {
        guard item.strokeTime > 0 else { return }
        item.drawingDelay = next
        next += min(item.strokeTime / 5, (0.18 - next) / 3)
    }
}

public struct OverlayItem: Equatable, Identifiable, Sendable {
    public var id: String { model.id }
    public let monitor: Monitor
    public var born: Date
    public private(set) var writtenAt: Date
    private var contentChanged: Date
    public var until: Date?
    public var follows: Bool
    public var hidden = false
    public var revision = UUID()
    // Only model results owned by the current automatic task can be
    // retired on a topic switch. A manual edit takes ownership back.
    var automaticResult = false
    var shapeOnly = false

    private var model: Pin
    private var edit: InkCaptionEdit
    private var motion: InkStrokeMotion
    package private(set) var stroke: InkStroke
    package var drawingDelay: TimeInterval = 0
    var connection: InkConnection?
    var manuallyPositioned = false
    static let archivePrivacyLimit: TimeInterval = 10 * 60
    private var archiveDeadline: Date?
    var archivedAt: Date? {
        didSet { if archivedAt == nil { archiveDeadline = nil } }
    }
    var inArchiveUntil: Date {
        let limit = (archivedAt ?? born) + Self.archivePrivacyLimit
        return min(archiveDeadline ?? limit, limit)
    }
    mutating func archive(at now: Date, until deadline: Date) {
        archivedAt = now
        archiveDeadline = deadline
    }
    var archiveBytes: Int {
        MemoryLayout<Self>.stride + model.caption.utf8.count + model.id.utf8.count
            + model.path.count * MemoryLayout<Spot>.stride
    }

    public var pin: Pin {
        get { model }
        set {
            if newValue.caption != model.caption {
                edit = InkCaptionEdit(from: edit.original, to: newValue.caption)
            }
            let bounds = CGRect(origin: .zero, size: monitor.bounds.size)
            if !stroke.matches(newValue, in: bounds) { stroke = InkStroke(newValue, in: bounds) }
            model = newValue
        }
    }

    public init(_ pin: Pin, monitor: Monitor, born: Date = Date(), follow: Bool = false) {
        model = pin
        edit = pin.caption.isEmpty ? .empty : InkCaptionEdit(from: "", to: pin.caption)
        stroke = InkStroke(pin, in: CGRect(origin: .zero, size: monitor.bounds.size))
        motion = InkStrokeMotion(length: stroke.length, viewport: monitor.bounds.size)
        self.monitor = monitor
        self.born = born
        writtenAt = born
        contentChanged = born
        follows = follow
        schedule()
    }

    public var strokeTime: TimeInterval { motion.duration }

    public func strokeFraction(age: TimeInterval) -> Double { motion.fraction(age) }

    public func caption(at now: Date) -> String {
        edit.render(at: now.timeIntervalSince(writtenAt))
    }

    mutating func write(_ replacement: String, now: Date) {
        guard model.caption != replacement else { return }
        // Keep the original clock while appending to an unfinished stream.
        // Starting over for every token could hold the first glyph forever.
        let appending = !model.caption.isEmpty && replacement.hasPrefix(model.caption) &&
            now < writtenAt + edit.duration
        let snapshot = appending ? edit.original : caption(at: now)
        if !appending { writtenAt = now }
        edit = InkCaptionEdit(from: snapshot, to: replacement)
        model.caption = replacement
        contentChanged = now
        schedule()
    }

    func acceptsUpdate(_ pin: Pin, on display: Monitor, follow: Bool, now: Date) -> Bool {
        guard monitor == display, follows == follow, !hidden, (until ?? .distantFuture) > now,
              model.style == pin.style, model.path == pin.path, model.attachedTo == pin.attachedTo else { return false }
        if model.area == pin.area && model.origin == pin.origin { return true }
        guard let connection else { return false }
        return model.area.w == pin.area.w && model.area.h == pin.area.h &&
            connection.tip == pin.area.center &&
            (connection.automaticTail ? pin.origin == nil : connection.origin == pin.origin)
    }

    mutating func replaceContent(with incoming: Pin, now: Date) {
        // Revoke stale model offers without replaying completed strokes.
        revision = UUID()
        reference = nil
        requestedCenter = nil
        var content = incoming
        if connection != nil {
            content.origin = model.origin
            content.area = model.area
        }
        if content != model {
            write(content.caption, now: now)
            pin = content
            contentChanged = now
            schedule()
        }
    }

    @discardableResult
    mutating func continuePath(from old: OverlayItem) -> Bool {
        guard model.style == old.model.style, old.monitor == monitor,
              model.attachedTo == old.model.attachedTo else { return false }
        let now = born
        if model.path == old.model.path {
            // A reposition, resize or colour update is the same stroke.
            // Freeze its timeline even if its projected length changes.
            motion = old.motion
            born = old.born
            drawingDelay = old.drawingDelay
        } else {
            guard model.style == .line, old.model.path.count >= 2,
                  model.path.starts(with: old.model.path), stroke.length > old.stroke.length else { return false }
            let age = now.timeIntervalSince(old.born) - old.drawingDelay
            let start = old.strokeFraction(age: age) * old.stroke.length / stroke.length
            let velocity = old.motion.velocity(age, length: old.stroke.length)
            motion = InkStrokeMotion(length: stroke.length, viewport: monitor.bounds.size,
                                     start: start, velocity: velocity)
            drawingDelay = max(0, -age)
        }
        let replacement = model.caption
        model.caption = old.model.caption
        edit = old.edit
        writtenAt = old.writtenAt
        if replacement == old.model.caption { schedule() }
        else { write(replacement, now: now) }
        return true
    }

    /// Caption and stroke run concurrently. A visual stagger does not
    /// extend lifetime or cause a regular review to re-open the item.
    package func animationEnd(stagger: TimeInterval = 0) -> Date {
        max(born + strokeTime + (model.style == .label ? 0 : stagger), writtenAt + edit.duration)
    }

    mutating func schedule() {
        guard let dwell = InkReading.dwell(model) else { until = nil; return }
        until = max(contentChanged + dwell, animationEnd(stagger: drawingDelay) + 1)
    }

    /// Translate from the last authoritative geometry. Repeated excursions
    /// to the edge must not permanently flatten a path or its arrow tail.
    private struct Pose: Equatable, Sendable {
        let root: Spot
        let area: Patch
        let origin: Spot?
        let path: [Spot]
    }
    private var reference: Pose?
    private var requestedCenter: Spot?
    func alreadyFollowing(_ position: Spot) -> Bool {
        !hidden && (requestedCenter ?? model.area.center) == position
    }

    mutating func translate(root: Spot, to center: Spot, tracking: Bool) {
        let pose = (tracking ? reference : nil) ??
            Pose(root: root, area: model.area, origin: model.origin, path: model.path)
        let dx = center.x - pose.root.x, dy = center.y - pose.root.y
        // A return to the authoritative position must be the same snapshot
        // as before the movement, including the tracking bookkeeping.
        let away = tracking && (dx != 0 || dy != 0)
        reference = away ? pose : nil
        requestedCenter = away ? center : nil
        func moved(_ point: Spot) -> Spot { Spot(point.x + dx, point.y + dy).clamped() }
        var updated = model
        updated.area = dx == 0 && dy == 0 ? pose.area : pose.area.moving(center: moved(pose.area.center))
        updated.origin = pose.origin.map(moved)
        updated.path = pose.path.map(moved)
        pin = updated
        hidden = false
    }
}
