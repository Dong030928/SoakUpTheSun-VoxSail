import Foundation
#if VOX_ENGINE && canImport(VoxCompute)
    import VoxCompute
#endif

/// Integer distances only. No model or font data is persisted here.
/// A pure Swift build keeps using the reference classifier.
package enum FeatureRows {
    #if VOX_ENGINE && canImport(VoxCompute)
        package static let available = true
    #else
        package static let available = false
    #endif

    package static func distances(_ table: [UInt8], from key: [UInt8]) -> [UInt32]? {
        #if VOX_ENGINE && canImport(VoxCompute)
            guard (1...4096).contains(key.count), !table.isEmpty, table.count <= 4096 * 4096,
                table.count.isMultiple(of: key.count), table.count / key.count <= 65536, EngineInfo.ready
            else { return nil }
            let rows = table.count / key.count
            var out = [UInt32](repeating: 0, count: rows)
            let written = table.withUnsafeBufferPointer { matrix in
                key.withUnsafeBufferPointer { vector in
                    out.withUnsafeMutableBufferPointer { scores in
                        vs_row_distances(
                            matrix.baseAddress, matrix.count, vector.baseAddress, vector.count,
                            scores.baseAddress, scores.count)
                    }
                }
            }
            return written == rows ? out : nil
        #else
            return nil
        #endif
    }
}
