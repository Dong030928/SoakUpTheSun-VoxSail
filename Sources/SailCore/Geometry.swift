import CoreGraphics
import Foundation

/// The planner works on fractions of one selected screen, with (0,0) at its top left.
/// The same geometry is used by the simulator, Core Graphics and the annotation view.
public struct Spot: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
    public var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }
    public func inRect(_ rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
    }
    public func distance(to other: Self) -> Double { hypot(x - other.x, y - other.y) }
    public func clamped() -> Self { Spot(min(1, max(0, x)), min(1, max(0, y))) }
}

public struct Patch: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
    public init(around p: Spot, width: Double, height: Double) {
        let w = min(width, 1)
        let h = min(height, 1)
        self.init(min(1 - w, max(0, p.x - w / 2)), min(1 - h, max(0, p.y - h / 2)), w, h)
    }
    public static let full = Patch(0, 0, 1, 1)
    public var valid: Bool { x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= 1.000001 && y + h <= 1.000001 }
    public var center: Spot { Spot(x + w / 2, y + h / 2) }
    public func rect(in frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + x * frame.width, y: frame.minY + y * frame.height, width: w * frame.width,
            height: h * frame.height)
    }
    public func projecting(_ location: Spot) -> Spot { Spot(x + location.x * w, y + location.y * h).clamped() }
    public func projecting(_ patch: Patch) -> Patch {
        Patch(x + patch.x * w, y + patch.y * h, patch.w * w, patch.h * h)
    }
    public func contains(_ p: Spot) -> Bool { p.x >= x && p.y >= y && p.x <= x + w && p.y <= y + h }
    /// A repeated OCR read of identical pixels can move a center by a few
    /// hundred floating-point units. This allowance is a fraction of the
    /// display (under a millionth of a pixel at 8K), not a control hit slop.
    /// Never move the approved click, and still require it to be in the box.
    func confirmsCenter(_ approved: Spot) -> Bool {
        valid && approved.valid && contains(approved) && center.distance(to: approved) <= 1e-10
    }
    public func moving(center p: Spot) -> Patch { Patch(around: p, width: w, height: h) }
}
