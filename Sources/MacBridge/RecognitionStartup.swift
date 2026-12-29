import CoreGraphics
import Foundation
import SailCore

/// A failed first initialization can affect all later recognition in one
/// process. On a cold start prime the system recognizer outside the process
/// that will actually inspect the user's windows. The child can only draw
/// a synthetic card. No image, file, user input or model setting is passed in.
enum RecognitionStartup {
    static let argument = "--internal-text-warmup"
    private static let state = Registration()
    private final class Registration: @unchecked Sendable {
        private let lock = NSLock()
        private var identity: RecognitionRelay.Identity?
        private var primed = false
        func ready() {
            lock.lock()
            defer { lock.unlock() }
            primed = true
        }
        var readDeadline: Int {
            lock.lock()
            defer { lock.unlock() }
            return primed ? 25_000 : 55_000
        }
        func register() {
            lock.lock()
            defer { lock.unlock() }
            identity = Bundle.main.executableURL.flatMap { RecognitionRelay.Identity($0) }
        }
        func get() -> RecognitionRelay.Identity? {
            lock.lock()
            defer { lock.unlock() }
            return identity
        }
    }

    static var readDeadline: Int { state.readDeadline }

    // The standby itself does not need to wait behind the main process's
    // synchronous warmup. Only the registered host can provide a binary.
    static func standby(for image: CGImage, fieldUnits: Int = 0, hasSymbol: Bool = false, brief: Bool = false)
        -> FrameRead.Source?
    {
        let header = RecognitionRelay.Header(
            width: image.width, height: image.height, pass: "standard",
            verifyRows: fieldUnits == 0, fieldUnits: fieldUnits, hasSymbol: hasSymbol, brief: brief)
        guard let binary = state.get(), header.valid else { return nil }
        return { try RecognitionRelay.read(image, header: header, binary: binary) }
    }

    static func recover(_ image: CGImage, pass: TextVision.Pass) throws -> [WordBox]? {
        guard let binary = state.get() else { return nil }
        return try RecognitionRelay.read(image, pass: pass, binary: binary)
    }

    static func register() {
        if RecognitionRelay.recognizes(CommandLine.arguments) {
            do {
                try RecognitionRelay.serve()
                exit(0)
            } catch {
                exit(5)
            }
        }
        if isChild(CommandLine.arguments) {
            // Run before NSApplication, the status item and any input hooks.
            guard let image = TextVision.warmCard() else { exit(3) }
            for _ in 0..<2 {
                guard let words = try? TextVision.recognize(image, pass: .standard, routing: .system),
                    !words.isEmpty
                else { exit(4) }
            }
            exit(0)
        }
        state.register()
    }

    static func isChild(_ args: [String]) -> Bool {
        args.count == 2 && args.last == argument
    }
    static func filtered(_ env: [String: String]) -> [String: String] {
        env.filter { ["HOME", "TMPDIR", "LANG", "LC_ALL", "USER", "LOGNAME"].contains($0.key) }
    }

    struct Probe: Sendable {
        let elapsed: Int
        let status: Int32
    }
    /// Swift initializes this once even if a real request races a preheat.
    /// Unit test hosts and other applications that don't opt in never spawn.
    static let probe: Probe = {
        guard let identity = state.get(), identity.current else { return Probe(elapsed: 0, status: -1) }
        defer { state.ready() }
        let binary = identity.file
        let start = ProcessInfo.processInfo.systemUptime
        let process = Process()
        process.executableURL = binary
        process.arguments = [argument]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = filtered(ProcessInfo.processInfo.environment)
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return Probe(elapsed: 0, status: -2) }
        let timely = done.wait(timeout: .now() + 24) == .success
        if !timely && process.isRunning { process.terminate() }
        let duration = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        // The child is only a warm-up. Success or failure can never be used
        // as evidence about the contents of an actual screen.
        return Probe(elapsed: duration, status: timely ? process.terminationStatus : -3)
    }()
}

extension TextVision {
    /// Opt-in by an executable hosting this bridge. No work until first use.
    public static func prepareForLaunch() { RecognitionStartup.register() }
}
