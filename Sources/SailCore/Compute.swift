import Foundation

public enum EngineInfo {
    #if VOX_ENGINE && canImport(VoxCompute)
        public static let name = "Rust · VoxCompute"
        public static var ready: Bool { vs_abi() == 1 }
    #else
        public static let name = "Swift · 内置处理"
        public static let ready = true
    #endif
}

#if canImport(VoxCompute)
    import VoxCompute
    extension Luma {
        func acceleratedDifference(from old: Luma, area: Patch = .full, threshold: Int = 20) -> Double? {
            guard width == old.width, height == old.height, area.valid, (0...255).contains(threshold),
                pixels.count <= 4096 * 4096
            else { return nil }
            let zone = area.rect(in: CGRect(x: 0, y: 0, width: width, height: height)).integral
            let loX = max(0, Int(zone.minX))
            let loY = max(0, Int(zone.minY))
            let hiX = min(width, Int(zone.maxX))
            let hiY = min(height, Int(zone.maxY))
            guard loX < hiX, loY < hiY else { return nil }
            let rect = VSRegion(
                width: UInt32(width), height: UInt32(height), left: UInt32(loX), top: UInt32(loY),
                right: UInt32(hiX), bottom: UInt32(hiY))
            let count = pixels.withUnsafeBufferPointer { now in
                old.pixels.withUnsafeBufferPointer { previous in
                    vs_changed(now.baseAddress, now.count, previous.baseAddress, previous.count, rect, UInt8(threshold))
                }
            }
            guard count >= 0 else { return nil }
            return Double(count) / Double((hiX - loX) * (hiY - loY))
        }
    }
    extension Tile {
        func acceleratedFind(in image: Luma) -> TrackingResult? {
            guard width == image.width, height == image.height, image.pixels.count <= 4096 * 4096 else { return nil }
            let signature = trace.map { VSTone(index: UInt32($0.offset), tone: UInt32($0.value)) }
            let hit = image.pixels.withUnsafeBufferPointer { bitmap in
                signature.withUnsafeBufferPointer { specs in
                    vs_locate(
                        bitmap.baseAddress, bitmap.count, UInt32(width), UInt32(height), specs.baseAddress,
                        specs.count, UInt32(bounds.width), UInt32(bounds.height), UInt32(gate))
                }
            }
            if hit == -2 { return .ambiguous }
            if hit == -1 { return .hidden }
            guard hit >= 0, hit < image.pixels.count else { return nil }
            let dx = Int(hit) % width - Int(bounds.minX)
            let dy = Int(hit) / width - Int(bounds.minY)
            if abs(dx) <= 1 && abs(dy) <= 1 { return .stationary }
            return .shifted(
                Spot(center.x + Double(dx) / Double(width), center.y + Double(dy) / Double(height)).clamped())
        }
    }
#endif

extension Luma {
    public func outlines(limit: Int = 100) -> [Patch] {
        #if VOX_ENGINE && canImport(VoxCompute)
            let n = min(256, max(1, limit))
            var targets = [VSRegion](repeating: VSRegion(), count: n)
            let count = pixels.withUnsafeBufferPointer { frame in
                targets.withUnsafeMutableBufferPointer { output in
                    vs_boxes(
                        frame.baseAddress, frame.count, UInt32(width), UInt32(height), output.baseAddress, output.count)
                }
            }
            return targets.prefix(count).compactMap { r in
                guard r.left < r.right, r.top < r.bottom, r.width == width, r.height == height else { return nil }
                let patch = Patch(
                    Double(r.left) / Double(width), Double(r.top) / Double(height),
                    Double(r.right - r.left) / Double(width), Double(r.bottom - r.top) / Double(height))
                return patch.valid ? patch : nil
            }
        #else
            return scalarOutlines(limit: limit)
        #endif
    }
}
