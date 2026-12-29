import Combine
import Foundation
import Darwin

/// A bounded, in-process view and a single FIFO writer. Rendering and capturing
/// events never wait for disk. The only synchronous drain is at process exit.
@MainActor public final class LatencyArchive: ObservableObject {
    public private(set) var retention: LatencyRetention
    public private(set) var warning = ""
    public private(set) var loading = false
    private var rows: [LatencySample] = []
    public var count: Int { rows.count }
    private var epoch: UInt64 = 0
    private var refreshPending = false
    private var expiry: Task<Void,Never>?
    private let writer: LatencyFile?
    private let queue = DispatchQueue(label: "net.voxsail.timing", qos: .utility)

    public init(directory: URL?, retention: LatencyRetention) {
        self.retention = retention
        writer = directory.map { LatencyFile(directory: $0) }
        if retention.savesToDisk { restore() }
    }

    private func restore() {
        guard let writer else { return }
        loading = true
        let ticket = epoch
        queue.async { [weak self] in
            do {
                let previous = try writer.load(at: Date())
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket == self.epoch else { return }
                    self.loading = false
                    self.rows = Array((previous + self.rows).suffix(LatencyFile.maxRows))
                    self.changed()
                    self.scheduleExpiry()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket == self.epoch else { return }
                    self.loading = false
                    self.warn()
                }
            }
        }
    }

    func append(_ sample: LatencySample) {
        guard retention != .disabled else { return }
        if rows.count >= LatencyFile.maxRows { rows.removeFirst(LatencyFile.maxRows / 10) }
        rows.append(sample)
        changed()
        guard retention.savesToDisk else { return }
        scheduleExpiry()
        perform { try $0.append(sample) }
    }

    /// Append order is also the tie breaker for events within one millisecond.
    public func snapshot(at now: Date = Date()) -> [LatencySample] {
        if !retention.savesToDisk { return rows }
        return rows.filter { retention.accepts($0.time, at: now) }
    }

    public func apply(_ next: LatencyRetention) {
        guard next != retention else { return }
        let previous = retention
        retention = next
        epoch &+= 1
        loading = false
        warning = ""
        expiry?.cancel()
        expiry = nil
        // No session-only row is ever copied to disk when persistence starts.
        // Drop the previous scope on any change, including pending restoration.
        rows.removeAll()
        if previous.savesToDisk || next == .disabled { perform { try $0.purge() } }
        if next.savesToDisk { restore() }
        changed()
    }

    public func purge() {
        epoch &+= 1
        loading = false
        warning = ""
        expiry?.cancel()
        expiry = nil
        rows.removeAll()
        perform { try $0.purge() }
        changed()
    }

    public func finish() {
        expiry?.cancel()
        expiry = nil
        queue.sync {}
    }

    private func perform(_ operation: @escaping @Sendable (LatencyFile) throws -> Void) {
        guard let writer else { return }
        let ticket = epoch
        queue.async { [weak self] in
            do { try operation(writer) }
            catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == ticket else { return }
                    self.warn()
                }
            }
        }
    }

    private func warn() {
        warning = "无法读写本机诊断文件，请检查目录权限。最新记录可能只在本次运行中可用。"
        changed()
    }

    private func scheduleExpiry() {
        guard retention.savesToDisk, expiry == nil, let first = rows.map(\.time).min() else { return }
        let deadline = first.addingTimeInterval(Double(retention.rawValue) * 86400)
        let seconds = min(3600, max(1, deadline.timeIntervalSinceNow + 0.5))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.expiry = nil
            self.prune()
        }
    }

    public func prune(at now: Date = Date()) {
        guard retention.savesToDisk else { return }
        let before = rows.count
        rows.removeAll { !retention.accepts($0.time, at: now) }
        if rows.count != before { changed() }
        perform { try $0.prune(at: now) }
        scheduleExpiry()
    }

    private func changed() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshPending = false
            self?.objectWillChange.send()
        }
    }
}

/// Accessed exclusively by LatencyArchive.queue. One newline is a commit
/// boundary. A truncated last line does not cost all the preceding turns.
private final class LatencyFile: @unchecked Sendable {
    static let maxBytes = 5 * 1024 * 1024
    static let maxRows = 12_000
    private let directory: URL
    private let url: URL
    private let manager = FileManager.default
    private var oldest: Date?
    private var count = 0
    private enum Failure: Error { case invalidFile }

    init(directory: URL) {
        self.directory = directory
        url = directory.appendingPathComponent("latency-v1.jsonl")
    }

    private func prepare(create: Bool) throws -> Bool {
        if !manager.fileExists(atPath: directory.path) {
            guard create else { return false }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalidFile }
        if create && count == 0 {
            var folder = directory
            var metadata = URLResourceValues()
            metadata.isExcludedFromBackup = true
            try? folder.setResourceValues(metadata)
        }
        return true
    }

    private func handle(write: Bool) throws -> FileHandle {
        let access = write ? O_WRONLY | O_CREAT | O_APPEND : O_RDONLY
        let fd = Darwin.open(url.path, access | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure.invalidFile }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_size <= Self.maxBytes,
              !write || fchmod(fd, 0o600) == 0 else {
            Darwin.close(fd)
            throw Failure.invalidFile
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    @discardableResult func load(at date: Date, compact: Bool = false) throws -> [LatencySample] {
        guard try prepare(create: false), manager.fileExists(atPath: url.path) else {
            count = 0
            oldest = nil
            return []
        }
        let input = try handle(write: false)
        let data = try input.readToEnd() ?? Data()
        try input.close()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var seen = Set<UUID>()
        var retained = [LatencySample]()
        for line in data.split(separator: 10) {
            guard line.count <= 1024, let row = try? decoder.decode(LatencySample.self, from: Data(line)),
                  row.time <= date.addingTimeInterval(300), LatencyRetention.threeDays.accepts(row.time, at: date),
                  seen.insert(row.id).inserted else { continue }
            retained.append(row)
        }
        if compact || retained.count > Self.maxRows {
            retained = Array(retained.suffix(Self.maxRows * 9 / 10))
        }
        // Re-encoding also strips unknown fields before a file is reused.
        var canonical = try LatencySample.export(retained)
        while canonical.count > Self.maxBytes - (compact ? Self.maxBytes / 10 : 0), !retained.isEmpty {
            retained.removeFirst(max(1,retained.count / 10))
            canonical = try LatencySample.export(retained)
        }
        if canonical != data {
            try canonical.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        oldest = retained.map(\.time).min()
        count = retained.count
        return retained
    }

    func append(_ row: LatencySample) throws {
        let data = try LatencySample.export([row])
        guard data.count <= 1024, try prepare(create: true) else { throw Failure.invalidFile }
        let output = try handle(write: true)
        let bytes = try output.seekToEnd()
        if bytes + UInt64(data.count) > UInt64(Self.maxBytes) || count >= Self.maxRows {
            try output.close()
            try load(at: Date(), compact: true)
            let trimmed = try handle(write: true)
            try trimmed.write(contentsOf: data)
            try trimmed.close()
        } else {
            try output.write(contentsOf: data)
            try output.close()
        }
        count += 1
        oldest = min(oldest ?? row.time, row.time)
    }

    func prune(at date: Date) throws {
        if let oldest, !LatencyRetention.threeDays.accepts(oldest, at: date) { try load(at: date) }
    }

    func purge() throws {
        if try prepare(create: false), manager.fileExists(atPath: url.path) {
            let input = try handle(write: false)
            try input.close()
            try manager.removeItem(at: url)
        }
        count = 0
        oldest = nil
    }
}
