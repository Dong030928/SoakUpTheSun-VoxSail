import Combine
import Foundation

public struct ReportPolicy: Codable, Equatable, Sendable {
    public var enabled = false
    public var saveGoal = false
    public var days = 14
    public var megabytes = 2
    public init() {}
    public var normalized: Self {
        var s = self
        s.days = min(90, max(1, days))
        s.megabytes = min(16, max(1, megabytes))
        if !enabled { s.saveGoal = false }
        return s
    }
}

/// A diagnostic row deliberately cannot represent frames, sound, recognized
/// labels, input payloads, model responses, account names, or credentials.
/// The original request is an additional, separately consented field.
public struct RunReport: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let mode: DriveMode
    public let practice: Bool
    public let outcome: String
    public let steps: Int
    public fileprivate(set) var requests: Int
    public let durationMS: Int
    public var request: String?
    init?(_ trip: Trip, saveGoal: Bool) {
        guard !trip.phase.active, trip.phase != .ready, let date = trip.ended else { return nil }
        id = trip.id
        self.date = date
        mode = trip.mode
        practice = trip.rehearsal
        outcome = trip.phase.rawValue
        steps = trip.steps.count
        requests = trip.requests
        durationMS = Int(min(86400, max(0, trip.duration)) * 1000)
        if saveGoal { request = String(trip.goal.prefix(1200)) }
    }
    public var title: String { TravelPhase(rawValue: outcome)?.title ?? "未知" }
}

@MainActor public final class ReportArchive: ObservableObject {
    @Published public private(set) var rows = [RunReport]()
    @Published public private(set) var warning = ""
    private var options: ReportPolicy
    private let directory: URL?
    private var writingAllowed = true
    public init(directory: URL?, settings: ReportPolicy, now: Date = Date()) {
        self.directory = directory
        self.options = settings.normalized
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try verifyDirectory()
            let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? .max) <= 16 * 1024 * 1024
            else {
                throw SailError("记录类型或大小无效。")
            }
            let values = try JSONDecoder().decode([RunReport].self, from: Data(contentsOf: file))
            guard Set(values.map(\.id)).count == values.count, values.count <= 10000 else { throw SailError("记录格式无效。") }
            rows = values
            trim(now: now, force: false)
        } catch {
            writingAllowed = false
            warning = "未能读取本机统计。原文件已保留，暂不添加新记录。"
        }
    }
    private var file: URL? { directory?.appending(path: "history-v1.json") }
    private func verifyDirectory() throws {
        guard let directory else { return }
        let resource = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard resource.isDirectory == true, resource.isSymbolicLink != true else { throw SailError("本机统计目录无效。") }
    }
    public func append(_ trip: Trip, now: Date = Date()) {
        guard options.enabled, writingAllowed, let report = RunReport(trip, saveGoal: options.saveGoal) else { return }
        if let index = rows.firstIndex(where: { $0.id == report.id }) {
            guard rows[index].date < report.date else { return }
            rows.remove(at:index)
        }
        rows.insert(report, at: 0)
        trim(now: now, force: true)
    }
    /// A background mark review belongs to the completed run. Never recreate
    /// a purged report or reattach its goal when the privacy setting changes.
    package func updateRequests(for id: UUID, ended: Date, count: Int, now: Date = Date()) {
        guard options.enabled, writingAllowed,
              let index = rows.firstIndex(where: { $0.id == id && $0.date == ended }),
              count > rows[index].requests else { return }
        rows[index].requests = count
        trim(now: now, force: true)
    }
    public func apply(_ policy: ReportPolicy, now: Date = Date()) {
        options = policy.normalized
        trim(now: now, force: false)
    }
    public func purge() {
        guard writingAllowed else { return }
        rows = []
        persist(Data())
    }
    private func trim(now: Date, force: Bool) {
        guard writingAllowed else { return }
        let before = rows
        let cut = now.addingTimeInterval(-Double(options.days) * 86400)
        var retained = Array(rows.filter { $0.date >= cut }.sorted { $0.date > $1.date }.prefix(10000))
        if !options.saveGoal {
            for i in retained.indices { retained[i].request = nil }
        }
        let cap = options.megabytes * 1024 * 1024
        do {
            let encoder = JSONEncoder()
            var encoded = try encoder.encode(retained)
            while encoded.count > cap && !retained.isEmpty {
                let keep = min(retained.count - 1, max(0, retained.count * cap / encoded.count))
                retained = Array(retained.prefix(keep))
                encoded = try encoder.encode(retained)
            }
            if before != retained { rows = retained }
            if force || before != retained { persist(encoded) }
        } catch { warning = "未能保存统计，最新数据仅保留在内存。" }
    }
    private func persist(_ data: Data) {
        guard let directory, let file else { return }
        let manager = FileManager.default
        do {
            if !rows.isEmpty {
                try manager.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            if manager.fileExists(atPath: directory.path) { try verifyDirectory() }
            if manager.fileExists(atPath: file.path) {
                let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard meta.isSymbolicLink != true, meta.isRegularFile == true else { throw SailError("统计文件无效。") }
            }
            if rows.isEmpty {
                if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
            } else {
                try data.write(to: file, options: .atomic)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            warning = ""
        } catch { warning = "未能更新磁盘中的统计，请检查目录权限。旧记录可能仍在磁盘。" }
    }
}
