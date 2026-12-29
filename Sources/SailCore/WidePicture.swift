import CoreGraphics
import Foundation

/// Optional reading aids. The complete shot is always encoded first and is
/// the sole coordinate reference. These decisions never trigger OCR or take
/// another screenshot, and the image budget stays at zero to two details.
enum WidePicture {
    struct Detail {
        let name: String
        let area: Patch
    }

    static func details(_ image: CGImage, frame: PictureRaster, context: PlanningContext,
                        settings: ModelSettings, inspecting: Bool) -> [Detail] {
        guard settings.share == .picture, settings.tuning.halves, !inspecting,
              context.crop == nil, context.comparison.isEmpty, context.recalled == nil,
              context.returnView == nil, image.width > settings.maxSide, image.width > image.height,
              frame.width < image.width else { return [] }
        let width = Double(image.width), height = Double(image.height)
        let limit = Double(settings.maxSide)
        let fullScale = Double(frame.width) / width
        // A full-height fragment can never exceed this magnification.
        guard min(1,limit / height) > fullScale else { return [] }
        let scene = context.scene, monitor = scene.monitor.bounds
        let body = 14 / max(1,monitor.width)
        let words = scene.words.filter { $0.area.valid }
        let line = words.lazy.map { $0.area.h * height / width }.min() ?? body
        // Keep at least one character of context at either side of the
        // seam, including a source pixel for rounding the crop outwards.
        let rim = min(0.125,max(body,line) + 1 / width)
        let middle = width / 2
        let needsBoth = context.trip.goal.hasAny(["对比","比较","两列","左右","两边","两侧","整屏","全屏","所有窗口"])
        var coverage = CGRect.null
        var protected = [CGRect]()
        func include(_ rect: CGRect, protect: Bool) {
            guard !rect.isEmpty, !rect.isInfinite else { return }
            coverage = coverage.union(rect)
            if protect { protected.append(rect) }
        }
        let source = CGRect(x:0,y:0,width:width,height:height)
        for word in words { include(word.area.rect(in:source),protect:true) }
        func projected(_ bounds:CGRect) -> CGRect {
            let visible = monitor.intersection(bounds)
            guard !visible.isNull, !monitor.isEmpty else { return .null }
            return CGRect(x:(visible.minX - monitor.minX) * width / monitor.width,
                          y:(visible.minY - monitor.minY) * height / monitor.height,
                          width:visible.width * width / monitor.width,
                          height:visible.height * height / monitor.height)
        }
        if let window = scene.windowBounds { include(projected(window),protect:false) }
        if case .bounds(let editor) = scene.focus.editorArea { include(projected(editor),protect:true) }

        func detail(_ left: Double, _ right: Double, named name: String) -> Detail {
            let start = max(0,floor(left)), end = min(width,ceil(right))
            return Detail(name:name,area:Patch(start / width,0,(end - start) / width,1))
        }
        let margin = ceil(width * rim)
        let ordinary = middle + margin
        // Only omit a side when every OCR box, the focused window/editor
        // and all visible contrast fit in one strip of at least equal detail.
        // Without corroborating visual evidence keep the two-sided view.
        if !needsBoth, !coverage.isNull, words.count == scene.words.count,
           let sample = scene.sample, let columns = contrastColumns(sample) {
            include(CGRect(x:columns.lowerBound * width,y:0,
                           width:(columns.upperBound - columns.lowerBound) * width,height:height),protect:false)
            let left = max(0,coverage.minX - margin), right = min(width,coverage.maxX + margin)
            if right - left <= ordinary {
                let label = right <= middle ? "左侧" : left >= middle ? "右侧" : "中部"
                return [detail(left,right,named:label)]
            }
        }

        // Move a cut past a crossing text run in whichever direction needs
        // the least extra area. Preserve the detail gain on ultrawide screens.
        var leftEnd = ordinary, rightStart = width - ordinary
        let budget = max(ordinary,min(width - margin,max(height,limit)))
        for block in protected.sorted(by: { $0.width < $1.width }) {
            guard block.minX < rightStart, block.maxX > leftEnd else { continue }
            let newLeft = block.maxX + margin, newRight = block.minX - margin
            if newLeft <= budget, newLeft - leftEnd <= rightStart - newRight {
                leftEnd = newLeft
            } else if width - newRight <= budget {
                rightStart = newRight
            }
        }
        return [detail(0,leftEnd,named:"左侧"),detail(rightStart,width,named:"右侧")]
            .filter { min(1,limit / max(height,$0.area.w * width)) > fullScale }
    }

    /// The live sample is already small. Even a one-level change counts.
    /// Never infer that a side is empty from a sparse or synthetic grid.
    private static func contrastColumns(_ image:Luma) -> ClosedRange<Double>? {
        guard image.width >= 32, image.height >= 16, image.pixels.count <= 448 * 448 else { return nil }
        var first = image.width, last = -1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * image.width + x, value = image.pixels[i]
                if (x > 0 && image.pixels[i-1] != value) ||
                    (y > 0 && image.pixels[i-image.width] != value) {
                    first = min(first,max(0,x - 1))
                    last = max(last,x + 1)
                }
            }
        }
        guard first < last else { return nil }
        return Double(first)/Double(image.width)...Double(last)/Double(image.width)
    }
}
