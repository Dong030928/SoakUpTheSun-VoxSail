import Foundation

/// Shared sRGB policy. The underlying wire colours, including legacy
/// swatches, stay stable when switching appearances or exporting a frame.
package enum InkContrast {
    private static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: Int) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    package static func ratio(_ foreground: UInt32, _ background: UInt32) -> Double {
        let a = luminance(foreground), b = luminance(background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // Calculate once for all labels, arrow halos, picker checks and previews.
    private static let foreground = Dictionary(uniqueKeysWithValues: InkColor.allCases.map { ink in
        let light = ratio(InkColor.white.rgb, ink.rgb)
        let dark = ratio(InkColor.black.rgb, ink.rgb)
        return (ink, light >= dark ? InkColor.white : InkColor.black)
    })
    static func text(on ink: InkColor) -> InkColor { foreground[ink] ?? .white }

    /// Preserve a brand tone whenever it already works on the surface.
    /// Only adjust text tokens. An explicitly chosen pen is never recoloured.
    package static func readable(_ rgb: UInt32, on surface: UInt32, minimum: Double = 4.5) -> UInt32 {
        guard ratio(rgb, surface) < minimum else { return rgb }
        let target: UInt32 = ratio(0, surface) > ratio(0xFFFFFF, surface) ? 0 : 0xFFFFFF
        var lo = 0, hi = 255
        func blended(_ weight: Int) -> UInt32 {
            func channel(_ shift: Int) -> UInt32 {
                let a = (rgb >> shift) & 255, b = (target >> shift) & 255
                return (a * UInt32(255 - weight) + b * UInt32(weight) + 127) / 255
            }
            return (channel(16) << 16) | (channel(8) << 8) | channel(0)
        }
        while lo < hi {
            let mid = (lo + hi) / 2
            if ratio(blended(mid), surface) >= minimum { hi = mid } else { lo = mid + 1 }
        }
        return blended(hi)
    }
}

/// Choose a divisor of the physical display rate so sparse caption updates
/// and low power mode do not force a continuously running high-speed clock.
package struct InkCadence: Equatable, Sendable {
    package let interval: TimeInterval

    package init(hertz: Int, animatedStrokes: Int, compact: Bool, lowPower: Bool) {
        let rate = hertz > 0 ? min(hertz, 240) : 60
        let ceiling: Int
        if lowPower || compact || animatedStrokes > 12 { ceiling = 30 }
        else if animatedStrokes == 0 { ceiling = 40 }
        else if animatedStrokes > 4 { ceiling = 60 }
        else { ceiling = 120 }
        interval = Double(max(1, (rate + ceiling - 1) / ceiling)) / Double(rate)
    }
}
