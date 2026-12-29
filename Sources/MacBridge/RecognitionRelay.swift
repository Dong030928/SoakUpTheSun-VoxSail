import CoreGraphics
import Darwin
import Foundation
import SailCore

/// A Vision initialization failure can become permanent for the lifetime
/// of a process. Only after the same bitmap has failed three times, try a
/// single read in another instance of the same local executable. The frame
/// and reply travel over an anonymous socket pair. No address, file, network
/// client, screen selector, user command, or credential crosses this boundary.
enum RecognitionRelay {
    static let argument = "--internal-read-frame"
    private static let maximum = 16_777_216
    private static let replyLimit = 2 * 1024 * 1024
    typealias Failure = LocalChannel.Failure
    typealias Channel = LocalChannel
    /// A cancelled frame can take a few poll intervals to leave the local
    /// reader. Give the next frame a bounded chance to acquire it. Never
    /// queue an unbounded backlog of screenshots or run two readers.
    final class Slot: @unchecked Sendable {
        private let permit = DispatchSemaphore(value: 1)
        func using<T>(wait: Int = 650, _ operation: () throws -> T) throws -> T {
            try Task.checkCancellation()
            let deadline = DispatchTime.now() + .milliseconds(wait)
            while permit.wait(timeout: min(deadline, .now() + .milliseconds(20))) == .timedOut {
                try Task.checkCancellation()
                if DispatchTime.now() >= deadline { throw Failure.unavailable }
            }
            defer { permit.signal() }
            try Task.checkCancellation()
            return try operation()
        }
    }
    private static let gate = Slot()

    struct Identity: Sendable, Equatable {
        let file: URL
        let volume: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int
        let nanos: Int
        init?(_ candidate: URL) {
            let resolved = candidate.resolvingSymlinksInPath()
            var info = stat()
            guard resolved.isFileURL, lstat(resolved.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                return nil
            }
            file = resolved
            volume = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
        var current: Bool { Self(file) == self }
    }
    struct Header: Codable {
        let width, height: Int
        let pass: String
        var verifyRows = false
        var fieldUnits = 0
        var hasSymbol = false
        var brief = false
        var valid: Bool {
            guard (1...16384).contains(width), (1...16384).contains(height),
                width <= maximum / height, let mode = TextVision.Pass(rawValue: pass)
            else { return false }
            if brief {
                return mode == .standard && !hasSymbol && !verifyRows && (1...24).contains(fieldUnits)
            }
            if fieldUnits != 0 {
                return !verifyRows && mode == .standard && (hasSymbol ? (4...34) : (2...192)).contains(fieldUnits)
            }
            return !hasSymbol && (!verifyRows || mode == .standard)
        }

        func allows(_ rows: [WordBox]) -> Bool {
            guard valid else { return false }
            if fieldUnits == 0 || rows.isEmpty { return true }
            guard rows.count == (brief ? 3 : 2), let first = rows.first, first.text.utf16.count == fieldUnits else {
                return false
            }
            if brief && !first.text.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) { return false }
            return rows.allSatisfy {
                !$0.requiresReview && $0.area.valid && first.text.utf16.elementsEqual($0.text.utf16)
            }
        }
    }
    private struct Row: Codable {
        let text: String
        let box: Patch
        let uncertain: Bool
    }
    static func decode(_ data: Data) throws -> [WordBox] {
        guard data.count <= replyLimit else { throw Failure.unavailable }
        let rows = try JSONDecoder().decode([Row].self, from: data)
        guard rows.count <= 700,
            rows.allSatisfy({ $0.box.valid && !$0.text.trimmed.isEmpty && $0.text.utf8.count <= 32768 })
        else { throw Failure.unavailable }
        return rows.map { WordBox($0.text, $0.box, requiresReview: $0.uncertain) }
    }

    static func recognizes(_ args: [String]) -> Bool { args.count == 2 && args.last == argument }

    /// This branch runs before any UI, TCC checks or worker registration.
    /// Only the anonymous inherited endpoint is used for input and output.
    static func serve() throws {
        let channel = try Channel(STDIN_FILENO, timeout: 30)
        let header = try JSONDecoder().decode(Header.self, from: channel.receive(limit: 256))
        guard header.valid, let pass = TextVision.Pass(rawValue: header.pass) else { throw Failure.unavailable }
        let size = header.width * header.height * 4
        let raw = try channel.receive(limit: size)
        guard raw.count == size, let source = CGDataProvider(data: raw as CFData),
            let image = CGImage(
                width: header.width, height: header.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: header.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: source,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure.unavailable }
        let boxes: [WordBox]
        if header.fieldUnits != 0 {
            boxes = try TextVision.fieldWords(
                image, length: header.fieldUnits, trailingSymbol: header.hasSymbol, brief: header.brief)
        } else if header.verifyRows {
            boxes = try TextVision.read(image)
        } else {
            boxes = try TextVision.recognize(image, pass: pass, routing: .system)
        }
        guard header.allows(boxes) else { throw Failure.unavailable }
        let encoded = try JSONEncoder().encode(
            boxes.map { Row(text: $0.text, box: $0.area, uncertain: $0.requiresReview) })
        guard encoded.count <= replyLimit else { throw Failure.unavailable }
        try channel.send(encoded)
    }

    static func read(
        _ image: CGImage, pass: TextVision.Pass, binary: Identity, verifyRows: Bool = false
    ) throws -> [WordBox] {
        let header = Header(width: image.width, height: image.height, pass: pass.rawValue, verifyRows: verifyRows)
        return try read(image, header: header, binary: binary)
    }

    static func read(_ image: CGImage, header: Header, binary: Identity) throws -> [WordBox] {
        guard header.valid, header.width == image.width, header.height == image.height, binary.current
        else { throw Failure.unavailable }
        return try gate.using { try run(image, header: header, binary: binary) }
    }

    private static func run(_ image: CGImage, header: Header, binary: Identity) throws -> [WordBox] {
        guard binary.current else { throw Failure.unavailable }
        var pixels = Data(count: header.width * header.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let ptr = bytes.baseAddress,
                let ctx = CGContext(
                    data: ptr, width: header.width, height: header.height, bitsPerComponent: 8,
                    bytesPerRow: header.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure.unavailable }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: header.width, height: header.height))
        }
        var ends = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw Failure.unavailable }
        let parent = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        defer {
            try? parent.close()
            try? child.close()
        }
        guard fcntl(parent.fileDescriptor, F_SETFD, FD_CLOEXEC) != -1 else { throw Failure.unavailable }
        let channel = try Channel(ends[0], timeout: 23)
        let task = Process()
        task.executableURL = binary.file
        task.arguments = [argument]
        task.environment = RecognitionStartup.filtered(ProcessInfo.processInfo.environment)
        task.standardInput = child
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        try child.close()
        guard binary.current else { throw Failure.unavailable }
        try channel.send(JSONEncoder().encode(header))
        try channel.send(pixels)
        let results = try decode(channel.receive(limit: replyLimit))
        guard header.allows(results) else { throw Failure.unavailable }
        try Task.checkCancellation()
        return results
    }
}
