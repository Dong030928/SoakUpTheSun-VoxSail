import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import os

/// Frames stay local until the caller rechecks the selected window.
/// The JPEG entry point is used for synthetic probes and compatibility.
/// Each peer owns a separate actor and therefore its own prediction history.
actor NativeScreenEncoder {
    private enum Failure: Error {
        case closed, invalidImage, pixelBuffer, malformedVideo, incompatibleProfile, missingKeyFrame
        case videoToolbox(OSStatus)
    }

    private struct Size: Equatable {
        let width: Int
        let height: Int

        init(_ image: CGImage) {
            // Level 3.1 permits 3,600 16x16 macroblocks per picture.
            // A square 1152-pixel image would exceed that limit. Round
            // out to even chroma boundaries without cropping the source.
            let w = image.width, h = image.height
            let longest = max(w, h)
            var side = min(LiveFilm.maximumSide, longest)
            while true {
                let scale = Double(side) / Double(longest)
                func aligned(_ pixels: Int) -> Int {
                    max(16, 2 * Int(ceil(Double(pixels) * scale / 2)))
                }
                let x = aligned(w), y = aligned(h)
                if (x + 15) / 16 * ((y + 15) / 16) <= 3600 {
                    width = x
                    height = y
                    return
                }
                side = ((side - 1) / 16) * 16
            }
        }
    }

    private var session: VTCompressionSession?
    private var size: Size?
    private var closed = false
    private var lastPTS = CMTime.invalid

    init() {}

    func close() {
        closed = true
        reset()
    }

    private func reset() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        size = nil
        lastPTS = .invalid
    }

    func encode(_ jpeg: Data, refresh: Bool) async throws -> Data {
        guard !closed else { throw Failure.closed }
        try Task.checkCancellation()
        return try encode(Self.open(jpeg), refresh:refresh)
    }

    /// Avoid decoding a lossy JPEG a second time for the video uplink.
    func encode(_ image:CGImage, refresh:Bool) throws -> Data {
        guard !closed else { throw Failure.closed }
        try Task.checkCancellation()
        return try autoreleasepool {
            let target = Size(image)
            if size != target {
                reset()
                session = try Self.makeSession(target)
                size = target
            }
            guard let session else { throw Failure.pixelBuffer }
            do {
                let pixels = try Self.render(image, size: target, session: session)
                try Task.checkCancellation()
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                let pts = lastPTS.isValid ? max(now, lastPTS + CMTime(value: 1, timescale: 90_000)) : now
                let frame = try Self.compress(pixels, session: session, pts: pts,
                                              keyFrame: refresh || !lastPTS.isValid)
                try Task.checkCancellation()
                lastPTS = pts
                return frame
            } catch {
                // A cancelled or lost reference must never be used to
                // predict the next packet the remote peer actually sees.
                reset()
                throw error
            }
        }
    }

    private static func open(_ jpeg: Data) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: LiveFilm.maximumSide,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard jpeg.starts(with: [0xff, 0xd8]),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0 else { throw Failure.invalidImage }
        return image
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw Failure.videoToolbox(status) }
    }

    private static func makeSession(_ size: Size) throws -> VTCompressionSession {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var created: VTCompressionSession?
        try check(VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created))
        guard let session = created else { throw Failure.pixelBuffer }
        do {
            let properties: [CFString: Any] = [
                // Plain Baseline on Apple silicon emits 42001f. Negotiate
                // Constrained Baseline (42x1xx0000) and verify the actual
                // SPS before sending it against the 42e01f WebRTC offer.
                kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel,
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                // Only encoder safety limits. ScreenCall chooses the actual
                // presentation cadence and can still force an earlier IDR.
                kVTCompressionPropertyKey_ExpectedFrameRate: LiveFilm.peakFPS,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: LiveFilm.maximumPredictions + 1,
                kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: LiveFilm.maximumKeyAge,
                kVTCompressionPropertyKey_AverageBitRate: max(180_000, size.width * size.height * 2)
            ]
            try check(VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary))
            try check(VTCompressionSessionPrepareToEncodeFrames(session))
            return session
        } catch {
            VTCompressionSessionInvalidate(session)
            throw error
        }
    }

    private static func render(_ image: CGImage, size: Size, session: VTCompressionSession) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard let pool = VTCompressionSessionGetPixelBufferPool(session),
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.pixelBuffer }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: base, width: size.width, height: size.height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)
        else { throw Failure.pixelBuffer }
        let w = CGFloat(size.width), h = CGFloat(size.height)
        let scale = min(w / CGFloat(image.width), h / CGFloat(image.height))
        let x = CGFloat(image.width) * scale, y = CGFloat(image.height) * scale
        // Fill padding on recycled surfaces before drawing the current frame.
        g.setFillColor(gray: 0, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        g.interpolationQuality = .high
        g.draw(image, in: CGRect(x: (w - x) / 2, y: (h - y) / 2, width: x, height: y))
        return buffer
    }

    private static func compress(_ pixels: CVPixelBuffer, session: VTCompressionSession,
                                 pts: CMTime, keyFrame: Bool) throws -> Data {
        let options = keyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        // VideoToolbox may invoke the handler synchronously or on its own
        // queue. Finish this single frame on the encoder actor before
        // accepting the next picture, a resize or a close.
        let output = OSAllocatedUnfairLock<Result<Data, Error>?>(initialState: nil)
        try check(VTCompressionSessionEncodeFrame(session, imageBuffer: pixels,
            presentationTimeStamp: pts, duration: .invalid, frameProperties: options,
            infoFlagsOut: nil) { status, flags, sample in
                let result = Result<Data, Error> {
                    try check(status)
                    guard !flags.contains(.frameDropped), let sample, CMSampleBufferDataIsReady(sample)
                    else { throw Failure.malformedVideo }
                    return try annexB(sample, requireIDR: keyFrame)
                }
                output.withLock { $0 = result }
            })
        try check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts))
        guard let result = output.withLock({ $0 }) else { throw Failure.malformedVideo }
        return try result.get()
    }

    /// Convert length-prefixed AVCC access units to Annex B. A new decoder
    /// can join at any IDR, including an unsolicited scene-change key frame.
    private static func annexB(_ sample: CMSampleBuffer, requireIDR: Bool) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { throw Failure.malformedVideo }
        var count = 0, header: Int32 = 0
        try check(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &header))
        let prefix = Int(header)
        guard [1, 2, 4].contains(prefix) else { throw Failure.malformedVideo }
        let length = CMBlockBufferGetDataLength(block)
        guard length > prefix else { throw Failure.malformedVideo }
        var bytes = Data(count: length)
        try bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { throw Failure.malformedVideo }
            try check(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base))
        }
        var ranges = [Range<Int>]()
        var offset = 0, idr = false, hasSlice = false
        while offset < length {
            guard length - offset >= prefix else { throw Failure.malformedVideo }
            var n = 0
            for _ in 0..<prefix { n = (n << 8) | Int(bytes[offset]); offset += 1 }
            guard n > 0, n <= length - offset else { throw Failure.malformedVideo }
            let type = bytes[offset] & 31
            if type == 5 { idr = true }
            if type == 1 || type == 5 { hasSlice = true }
            if type != 7 && type != 8 { ranges.append(offset..<(offset+n)) }
            offset += n
        }
        guard hasSlice else { throw Failure.malformedVideo }
        guard !requireIDR || idr else { throw Failure.missingKeyFrame }

        var result = Data()
        result.reserveCapacity(length + 128)
        let code: [UInt8] = [0, 0, 0, 1]
        if idr {
            var sps = false, pps = false
            for i in 0..<count {
                var pointer: UnsafePointer<UInt8>?, size = 0
                try check(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil))
                guard let pointer, size > 0 else { throw Failure.malformedVideo }
                let type = pointer[0] & 31
                if type == 7 {
                    guard size >= 4, pointer[1] == 0x42, pointer[2] & 0x4f == 0x40, pointer[3] <= 0x1f
                    else { throw Failure.incompatibleProfile }
                    sps = true
                } else if type == 8 { pps = true }
                else { continue }
                result.append(contentsOf: code)
                result.append(pointer, count: size)
            }
            guard sps && pps else { throw Failure.malformedVideo }
        }
        for range in ranges {
            result.append(contentsOf: code)
            result.append(bytes[range])
        }
        return result
    }
}
