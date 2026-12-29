import CoreGraphics
import CoreText
import Foundation

/// Immutable final typesetting plus a bounded cache for repeated animation
/// frames of the same text. A plate is measured once at its final size.
private final class InkTypesetting {
    let caption: String
    let fontSize: CGFloat
    let padded: CGSize
    private let font: CTFont
    private let full: CTFramesetter
    private let frames = NSCache<NSString, Frame>()

    private final class Frame {
        let value: CTFrame
        init(_ value: CTFrame) { self.value = value }
    }

    static func setter(_ text: String, font: CTFont) -> CTFramesetter {
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        return CTFramesetterCreateWithAttributedString(attributed)
    }

    init(_ caption: String, fontSize: CGFloat, compact: Bool, canvas: CGSize) {
        self.caption = caption
        self.fontSize = fontSize
        font = InkCaptionEdit.font(size: fontSize)
        let setter = Self.setter(caption, font: font)
        full = setter
        let maxWidth = max(1, canvas.width - 42)
        let maxHeight = max(1, canvas.height - 34)
        var width = min(compact ? 202 : 340, canvas.width * 0.64, maxWidth)
        func measure(at width: CGFloat) -> CGSize {
            let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
            return CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, size, nil)
        }
        var measured = measure(at: width)
        // Long or large captions need room for all lines. Widen before
        // consuming the bottom of the screen or clipping a final paragraph.
        if measured.height > min(maxHeight, canvas.height * 0.62) && width < maxWidth {
            let factor = measured.height / max(1, canvas.height * 0.62)
            width = min(maxWidth, ceil(width * factor))
            measured = measure(at: width)
            if measured.height > maxHeight && width < maxWidth { measured = measure(at: maxWidth) }
        }
        padded = CGSize(width: min(canvas.width, ceil(measured.width) + 26),
                        height: min(canvas.height, ceil(measured.height) + 18))
        frames.countLimit = 2
    }

    func draw(_ text: String, in context: CGContext, size: CGSize) {
        guard !text.isEmpty, size.width > 0, size.height > 0 else { return }
        // A growing prefix shares the final line breaks and glyph
        // positions. Only a correction with old text needs another frame.
        let prefix = text != caption && caption.hasPrefix(text)
        let source = prefix ? caption : text
        let key = "\(size.width)x\(size.height):\(source)" as NSString
        let frame: CTFrame
        if let cached = frames.object(forKey: key) {
            frame = cached.value
        } else {
            let setter = source == caption ? full : Self.setter(source, font: font)
            let rect = CGRect(origin: .zero, size: size)
            frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil)
            frames.setObject(Frame(frame), forKey: key)
        }
        guard prefix else { CTFrameDraw(frame, context); return }
        let end = text.utf16.count
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        guard !origins.isEmpty else { return }
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        for (number, line) in lines.enumerated() {
            let range = CTLineGetStringRange(line)
            guard range.location < end else { break }
            context.textPosition = origins[number]
            if range.location + range.length <= end {
                CTLineDraw(line, context)
                continue
            }
            // Core Text can reorder runs for bidirectional text. Select
            // glyphs by their UTF-16 source indices, not screen x offsets.
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                var indices = Array(repeating: CFIndex(0), count: count)
                CTRunGetStringIndices(run, CFRange(), &indices)
                var first = 0
                while first < count {
                    if indices[first] >= end { first += 1; continue }
                    var last = first + 1
                    while last < count && indices[last] < end { last += 1 }
                    context.textPosition = origins[number]
                    CTRunDraw(run, context, CFRange(location:first, length:last-first))
                    first = last
                }
            }
        }
    }
}

/// Screen points, top-left origin. Core Graphics executes the same stroke,
/// caption placement and lettering for the HUD and the planner's marked shot.
public struct PinDrawing {
    public private(set) var target: CGRect
    public private(set) var path: CGPath
    public let captionBox: CGRect?
    public let fontSize: CGFloat
    package private(set) var stroke: InkStroke
    private let compact: Bool
    private let text: InkTypesetting?

    public init(_ pin: Pin, bounds: CGRect, occupied: inout [CGRect], compact: Bool = false) {
        self.init(pin, bounds: bounds, occupied: &occupied, compact: compact, measured: nil, previous: nil)
    }

    init(_ pin: Pin, bounds: CGRect, occupied: inout [CGRect], compact: Bool,
         measured: InkStroke?, previous: PinDrawing?) {
        self.compact = compact
        target = InkOutline(pin, in: bounds).rect
        if let measured, measured.matches(pin, in: bounds) {
            stroke = measured
        } else if let prior = previous?.stroke, prior.matches(pin, in: bounds) {
            stroke = prior
        } else {
            stroke = InkStroke(pin, in: bounds)
        }
        path = stroke.path
        let scale: CGFloat = compact ? 13.5 / 16 : 1
        let requested: LetterSize = pin.lettering == .auto ? .normal : pin.lettering
        guard !pin.caption.isEmpty, bounds.width > 38, bounds.height > 30 else {
            fontSize = CGFloat(requested.points) * scale
            captionBox = nil
            text = nil
            return
        }
        func measuredText(_ size: LetterSize) -> InkTypesetting {
            let points = CGFloat(size.points) * scale
            if let cached = previous?.text, cached.fontSize == points, cached.caption == pin.caption {
                return cached
            }
            return InkTypesetting(pin.caption, fontSize: points, compact: compact, canvas: bounds.size)
        }
        var layout = measuredText(requested)
        if pin.lettering == .auto {
            // Decide from the actual wrapped plate, independent of the
            // text's encoding. Explicit sizes remain exact point requests.
            let heightShare = layout.padded.height / bounds.height
            let widthShare = layout.padded.width / bounds.width
            if heightShare > 0.2 || widthShare > 0.55 {
                layout = measuredText(.small)
            } else if !compact, heightShare < 0.07, widthShare < 0.24 {
                layout = measuredText(.large)
            }
        }
        fontSize = layout.fontSize
        text = layout
        let size = layout.padded
        if pin.style == .label {
            let desired = CGRect(
                x: max(bounds.minX + 6, min(target.minX, bounds.maxX - size.width - 6)),
                y: max(bounds.minY + 6, min(target.minY, bounds.maxY - size.height - 6)),
                width: size.width, height: size.height)
            if !occupied.contains(where: {
                let hit = $0.intersection(desired)
                return !hit.isNull && hit.width > 6 && hit.height > 5
            }) {
                captionBox = desired
                occupied.append(desired)
                return
            }
        }
        let box = PanelPlacement.label(size: size, target: target, canvas: bounds, occupied: occupied)
        captionBox = box
        occupied.append(box)
    }

    mutating func project(_ pin: Pin, connection: InkConnection, in index: InkTargetIndex) {
        guard let (origin, tip) = connection.projected(in: index) else { return }
        var projected = pin
        projected.origin = origin
        projected.area = pin.area.moving(center: tip)
        if !stroke.matches(projected, in: index.bounds) {
            stroke = InkStroke(projected, in: index.bounds)
            path = stroke.path
            target = InkOutline(projected, in: index.bounds).rect
        }
    }

    package func paint(_ pin: Pin, in g: CGContext, amount: Double = 1, caption: String? = nil,
                       onScreen: Bool = false, contrast: Bool = false, opacity: CGFloat = 1) {
        func color(_ ink: InkColor) -> CGColor {
            let rgb = ink.rgb
            return CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let ink = color(pin.ink), outline = color(pin.ink.letterColor)
        g.saveGState()
        defer { g.restoreGState() }
        g.setAlpha(opacity)
        g.setLineJoin(.round)
        g.setLineCap(.round)
        if amount > 0 && pin.style != .label {
            let visible = amount >= 1 ? path : stroke.prefix(amount)
            let width = InkPen.width(compact: compact)
            g.addPath(visible)
            g.setStrokeColor(contrast ? outline : outline.copy(alpha: 0.86) ?? outline)
            g.setLineWidth(width + (contrast ? 3.6 : 2.4))
            g.strokePath()
            g.addPath(visible)
            g.setStrokeColor(ink)
            g.setLineWidth(width)
            g.strokePath()
        }
        // Introduce the plate alongside the stroke. Long paths should
        // expose their explanation before the pen reaches the far end.
        let phase = min(1, max(0, amount * 2))
        let blend = phase * phase * (3 - 2 * phase)
        guard blend > 0, let box = captionBox, let text, box.width > 22, box.height > 14 else { return }
        g.setAlpha(opacity * blend)
        if pin.style != .label {
            let base = CGPoint(x: min(max(box.midX, target.minX), target.maxX),
                               y: min(max(box.midY, target.minY), target.maxY))
            let near = CGPoint(x: min(max(base.x, box.minX), box.maxX), y: min(max(base.y, box.minY), box.maxY))
            g.setLineWidth(1.6)
            g.setStrokeColor(ink)
            g.move(to: base)
            g.addLine(to: pin.background ? CGPoint(x: box.midX, y: box.midY) : near)
            g.strokePath()
        }
        let foreground = color(pin.captionInk)
        if pin.background {
            let plate = CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)
            g.saveGState()
            if onScreen { g.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: CGColor(gray: 0, alpha: 0.16)) }
            g.setFillColor(color(pin.plateInk))
            g.addPath(plate)
            g.fillPath()
            g.restoreGState()
            g.addPath(plate)
            g.setStrokeColor(foreground.copy(alpha: contrast ? 0.85 : 0.52) ?? foreground)
            g.setLineWidth(1.25)
            g.strokePath()
        } else {
            g.setShadow(offset: .zero, blur: contrast ? 1 : 2, color: outline)
        }
        g.setFillColor(foreground)
        g.translateBy(x: box.minX + 11, y: box.maxY - 7)
        g.scaleBy(x: 1, y: -1)
        g.textMatrix = .identity
        text.draw(caption ?? pin.caption, in: g, size: box.insetBy(dx: 11, dy: 7).size)
    }
}

enum PlannerPicture {
    static func marked(_ image:CGImage, size:Int, monitor:Monitor, marks:[OverlayItem],
                       avoiding:[Patch] = []) -> CGImage? {
        let items = marks.filter { $0.monitor == monitor && !$0.hidden && $0.pin.area.valid }
        let bounds = CGRect(origin:.zero,size:monitor.bounds.size)
        guard size >= 8, !items.isEmpty, bounds.width > 0, bounds.height > 0 else { return nil }
        return compose(image, raster: PictureRaster(image, limit: size), bounds: bounds) { g in
            let drawings = InkLayoutCache().layout(items, bounds: bounds, words: avoiding)
            for (item, drawing) in zip(items, drawings) {
                drawing.paint(item.pin, in: g)
            }
        }
    }
    /// Point inward from clear space. Preserve the original target, OCR
    /// boxes and high-contrast edges. A busy crop can remain unmarked.
    static func missed(_ point: Spot, in crop: Patch, image: CGImage,
                       sourceSize: CGSize? = nil, avoiding: [Patch] = []) -> CGImage? {
        guard point.valid, crop.valid, crop.contains(point) else { return nil }
        let raster = PictureRaster(image, limit: 1536)
        let bounds = raster.bounds
        guard min(bounds.width, bounds.height) >= 28,
              let plane = Luma(image: image, maxSide: 512) else { return nil }

        // CGImage.part expands the crop outwards to integral source pixels.
        // Reconstruct that exact transform before rounding to output pixels.
        var region = crop
        if let size = sourceSize {
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            let source = CGRect(origin: .zero, size: size)
            let actual = crop.rect(in: source).integral.intersection(source)
            guard !actual.isNull, !actual.isEmpty, actual.width == CGFloat(image.width),
                  actual.height == CGFloat(image.height) else { return nil }
            region = Patch(actual.minX / size.width, actual.minY / size.height,
                           actual.width / size.width, actual.height / size.height)
        }
        let w = bounds.width / region.w, h = bounds.height / region.h
        guard w.isFinite, h.isFinite else { return nil }
        let screen = CGRect(x: -region.x * w, y: -region.y * h, width: w, height: h)
        let center = point.inRect(screen)
        let protected = avoiding.filter(\.valid).map { $0.rect(in: screen).insetBy(dx: -2, dy: -2) }
        let radius = min(38, max(10, min(bounds.width, bounds.height) / 26))
        let wing = min(9, max(5, radius * 0.30))
        let stroke = max(2.5, wing / 2)
        let dark = CGColor(red: 0.05, green: 0.19, blue: 0.67, alpha: 1)
        let light = CGColor(red: 0.34, green: 0.92, blue: 1, alpha: 1)

        let sx = CGFloat(plane.width) / bounds.width, sy = CGFloat(plane.height) / bounds.height
        func ink(in box: CGRect) -> CGColor? {
            guard bounds.contains(box), !protected.contains(where: { $0.intersects(box) }) else { return nil }
            var low = 255, high = 0
            for y in Int(box.minY * sy)..<min(plane.height, Int(ceil(box.maxY * sy))) {
                for x in Int(box.minX * sx)..<min(plane.width, Int(ceil(box.maxX * sx))) {
                    let value = Int(plane.pixels[y * plane.width + x])
                    low = min(low, value)
                    high = max(high, value)
                    if high - low > 38 { return nil }
                }
            }
            return low + high >= 260 ? dark : light
        }

        var marks = [(CGPath, CGColor)]()
        func add(_ dx: CGFloat, _ dy: CGFloat) {
            for gap in [radius, radius + 2 * wing] {
                let tip = CGPoint(x: center.x + gap * dx, y: center.y + gap * dy)
                let base = CGPoint(x: tip.x + wing * dx, y: tip.y + wing * dy)
                let path = CGMutablePath()
                path.move(to: CGPoint(x: base.x + wing * dy, y: base.y - wing * dx))
                path.addLine(to: tip)
                path.addLine(to: CGPoint(x: base.x - wing * dy, y: base.y + wing * dx))
                if let color = ink(in: path.boundingBox.insetBy(dx: -stroke, dy: -stroke)) {
                    marks.append((path, color))
                    return
                }
            }
        }
        add(1, 0)
        add(-1, 0)
        add(0, 1)
        add(0, -1)
        if marks.count < 2 {
            // A corner click can leave every axial pointer outside the crop.
            let diagonal = CGFloat(0.5).squareRoot()
            for x in [-diagonal, diagonal] {
                for y in [-diagonal, diagonal] where marks.count < 2 { add(x, y) }
            }
        }
        guard !marks.isEmpty else { return nil }
        return compose(image, raster: raster, bounds: bounds) { g in
            g.setLineWidth(stroke)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            for (path, color) in marks {
                g.setStrokeColor(color)
                g.addPath(path)
                g.strokePath()
            }
        }
    }
    private static func compose(_ image: CGImage, raster: PictureRaster, bounds: CGRect,
                                draw: (CGContext) -> Void) -> CGImage? {
        guard let g = CGContext(data:nil,width:raster.width,height:raster.height,
              bitsPerComponent:8,bytesPerRow:4*raster.width,space:CGColorSpaceCreateDeviceRGB(),
              bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Draw directly into the final bitmap. Keep labels and strokes out of the resampler.
        g.interpolationQuality = .high
        g.draw(image, in: raster.bounds)
        g.translateBy(x:0,y:CGFloat(raster.height))
        g.scaleBy(x:CGFloat(raster.width)/bounds.width,y:-CGFloat(raster.height)/bounds.height)
        draw(g)
        return g.makeImage()
    }
}
