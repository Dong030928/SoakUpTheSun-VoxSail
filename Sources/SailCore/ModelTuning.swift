import Foundation

public enum ThinkingLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case automatic, none, low, medium, high
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .automatic: return "跟随模型"
        case .none: return "关闭"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }
}

public struct ModelTuning: Codable, Sendable, Equatable {
    public var socket = false
    public var priority = false
    public var first: ThinkingLevel = .automatic
    public var subsequent: ThinkingLevel = .automatic
    public var contextLimit = 32000
    // Existing archives carry an explicit integer, including 85. A missing
    // adaptive flag must not silently turn that choice into an auto preset.
    public var quality = 85 { didSet { adjustJPEG = nil } }
    private var adjustJPEG: Bool?
    public var adaptiveJPEG: Bool {
        get { adjustJPEG == true }
        set { adjustJPEG = newValue }
    }
    public var halves = false
    public var useVisibleControls: Bool?
    public var controls: Bool {
        get { useVisibleControls ?? false }
        set { useVisibleControls = newValue }
    }
    public var parallelReading: Bool?
    public var pictureFirst: Bool {
        get { parallelReading ?? true }
        set { parallelReading = newValue }
    }
    public var cachePrice: Double?
    public var secondAttemptMS: Int?
    private var adjustBackup: Bool?
    public var warmQuick: Bool?
    public init() {}
    public var retryDelay: Int {
        get { secondAttemptMS ?? 0 }
        set { secondAttemptMS = newValue; adjustBackup = nil }
    }
    public enum Backup: Hashable, Sendable {
        case automatic, fixed(Int)

        var enabled: Bool {
            switch self {
            case .automatic: true
            case .fixed(let delay): delay > 0
            }
        }

        func delay(using pace: ResponsePace) -> Duration {
            switch self {
            case .automatic: pace.interval
            case .fixed(let delay): .milliseconds(delay)
            }
        }
    }
    // Persist the established pair of fields. The marker is part of the
    // preferences format and must not drift with changes to runtime pacing.
    private static let automaticMarker = 2_500
    public var liveBackup: Backup {
        get { adjustBackup == true && retryDelay == Self.automaticMarker ? .automatic : .fixed(retryDelay) }
        set {
            switch newValue {
            case .automatic:
                secondAttemptMS = Self.automaticMarker
                adjustBackup = true
            case .fixed(let delay): retryDelay = delay
            }
        }
    }
    public var cachedRate: Double {
        get { cachePrice ?? 0 }
        set { cachePrice = newValue }
    }
}

extension ModelSettings {
    public var supportsAdaptiveJPEG: Bool {
        officialAPI && PictureSampling.glyphFloor(for: model) != nil
    }
    public var tuning: ModelTuning {
        get { custom ?? ModelTuning() }
        set { custom = newValue }
    }
    /// Subscription tokens never use this separate transport.
    public var acceptsSocket: Bool {
        guard api == .responses, streaming, account == nil, let url = try? endpoint() else { return false }
        return url.absoluteString == "https://api.openai.com/v1/responses"
    }
    public var officialAPI: Bool {
        guard account == nil, let address = try? endpoint() else { return false }
        return address.absoluteString == "https://api.openai.com/v1/" + api.path
    }
    func checkTuning() throws {
        let t = tuning
        guard (30...100).contains(t.quality), (4000...128000).contains(t.contextLimit),
            t.cachedRate.isFinite, t.cachedRate >= 0, t.cachedRate == 0 || t.cachedRate <= inputRate,
            t.retryDelay == 0 || (1000...15000).contains(t.retryDelay)
        else {
            throw SailError("请检查 JPEG 质量、上下文长度、备用请求时间和缓存单价。")
        }
        if t.socket && !acceptsSocket { throw SailError("长连接只用于 OpenAI 官方 Responses 流式 API。") }
        if t.priority && !officialAPI { throw SailError("快速服务仅适用于兼容的 OpenAI API 模型。") }
        if t.retryDelay > 0 && (account != nil || !streaming || (t.socket && !officialAPI)) {
            throw SailError("备用请求需要流式 API，复用连接时仅支持官方 Responses。")
        }
    }
}
