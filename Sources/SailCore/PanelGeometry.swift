import Foundation

/// Window frames have their origin at bottom left, Quartz screen events at top left.
/// Work in local fractions before crossing the boundary, including on a rotated secondary screen.
public enum PanelGeometry {
    public static func windowPoint(_ p: Spot, screen: CGRect) -> CGPoint {
        CGPoint(x: screen.minX + p.x * screen.width, y: screen.maxY - p.y * screen.height)
    }
    public static func localRect(_ panel: CGRect, screen: CGRect) -> CGRect {
        CGRect(x: panel.minX - screen.minX, y: screen.maxY - panel.maxY, width: panel.width, height: panel.height)
    }
    public static func captionClose(_ box: CGRect, screen: CGRect) -> CGRect {
        let x = min(screen.maxX-22, max(screen.minX, screen.minX + box.maxX-11))
        let y = min(screen.maxY-22, max(screen.minY, screen.maxY - box.minY-11))
        return CGRect(x:x,y:y,width:22,height:22)
    }
    public static func place(size: CGSize, visible: CGRect, screen: CGRect, avoid: [Spot], offset: Int = 0, targets: [Spot] = []) -> CGRect {
        let margin: CGFloat = 16
        let available = visible.insetBy(dx: margin, dy: margin)
        let w = min(size.width, available.width)
        let h = min(size.height, available.height)
        guard w > 0, h > 0 else { return visible }
        let middle = available.midX - w / 2
        let top = available.maxY - h
        let origin = [
            (middle, top), (middle, available.minY),
            (available.maxX - w, top), (available.minX, top),
            (available.minX, available.minY), (available.maxX - w, available.minY),
        ]
        let zones = avoid.map { windowPoint($0, screen: screen) }
        let choices = (0..<origin.count).map { i -> CGRect in
            let (x, y) = origin[(i + offset) % origin.count]
            return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        }
        let priority = targets.map { windowPoint($0, screen: screen) }
        let clear = choices.filter { candidate in
            !priority.contains(where: candidate.insetBy(dx: -62, dy: -50).contains)
        }
        // An annotation can yield to the dock. A pending click cannot.
        return clear.first { candidate in
            !zones.contains(where: candidate.insetBy(dx: -62, dy: -50).contains)
        } ?? clear.first ?? choices.first { candidate in
            !priority.contains(where: candidate.contains)
        } ?? choices[0]
    }
}
