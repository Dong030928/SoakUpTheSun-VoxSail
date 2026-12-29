import Foundation

/// A new channel per utterance keeps the remote buffer and the user's local authority
/// bounded by the same lifetime. Only the transcript of our own committed item can finish.
public struct VoiceWire: Sendable {
    public static let endpoint = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    public static let rate = 24000
    public static let model = "gpt-live-transcribe"
    private var item: String?
    private var committed = false
    private var sentCommit = false
    private var ended = false
    public private(set) var ready = false
    public private(set) var draft = ""
    public init() {}
    public enum Event: Equatable, Sendable {
        case ready
        case fragment(String)
        case final(String)
        case progress
    }
    static func json(_ data: [String: Any]) throws -> String {
        String(
            decoding: try JSONSerialization.data(withJSONObject: data, options: .withoutEscapingSlashes), as: UTF8.self)
    }
    public static func setup(_ policy: ListeningPolicy) throws -> String {
        let lang = policy.language.split(separator: "-").first?.lowercased() ?? "zh"
        let keywords = ([policy.wake] + policy.hints).filter { !$0.hasAny(["<", ">", "\r", "\n"]) }
        var options: [String: Any] = ["model": model, "delay": "low", "languages": [lang]]
        if !keywords.isEmpty { options["keywords"] = keywords }
        let input: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": rate] as [String: Any],
            "turn_detection": NSNull(), "transcription": options,
        ]
        let session: [String: Any] = ["type": "transcription", "audio": ["input": input]]
        return try json(["type": "session.update", "session": session])
    }
    public static func append(_ pcm: Data) throws -> String {
        guard !pcm.isEmpty, pcm.count <= 96000, pcm.count.isMultiple(of: 2) else { throw SailError("语音数据格式不支持。") }
        return try json(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }
    public mutating func commit() throws -> String {
        guard !sentCommit, ready, !ended else { throw Self.inconsistent }
        sentCommit = true
        return #"{"type":"input_audio_buffer.commit"}"#
    }
    private static let inconsistent = SailError("语音会话顺序异常。本句已丢弃，请重新说。")
    private mutating func bind(_ id: Any?) throws {
        guard let id = id as? String, !id.isEmpty, item == nil || item == id else { throw Self.inconsistent }
        item = id
    }
    public mutating func receive(_ data: Data) throws -> Event {
        guard !ended, data.count <= 1_000_000,
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let event = payload["type"] as? String
        else { throw Self.inconsistent }
        switch event {
        case "session.updated":
            guard !ready else { throw Self.inconsistent }
            if let config = payload["session"] as? [String: Any], let type = config["type"] as? String,
                type != "transcription"
            {
                throw SailError("语音服务未进入转写模式。")
            }
            ready = true
            return .ready
        case "error", "conversation.item.input_audio_transcription.failed":
            let error = payload["error"] as? [String: Any]
            switch error?["code"] as? String {
            case "invalid_api_key": throw SailError("实时转写的密钥无效，请重新保存。")
            case "insufficient_quota", "rate_limit_exceeded": throw SailError("实时转写服务限流或额度不足。")
            default: throw SailError("实时转写服务拒绝了请求，请检查密钥和模型访问权限。")
            }
        case "input_audio_buffer.committed":
            guard sentCommit, !committed else { throw Self.inconsistent }
            try bind(payload["item_id"])
            committed = true
        case "conversation.item.input_audio_transcription.delta":
            guard ready, let words = payload["delta"] as? String else { throw Self.inconsistent }
            try bind(payload["item_id"])
            draft += words
            guard draft.utf8.count <= 60_000 else { throw Self.inconsistent }
            return .fragment(draft)
        case "conversation.item.input_audio_transcription.completed":
            guard ready, sentCommit, committed, let result = payload["transcript"] as? String, result.count <= 12_000
            else { throw Self.inconsistent }
            try bind(payload["item_id"])
            ended = true
            return .final(result)
        default: break
        }
        return .progress
    }
}

/// One reader and one ordered sender. No automatic reconnect or replay after a partial turn.
@MainActor public final class SpeechChannel {
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private var events = VoiceWire()
    private let buffer: AsyncStream<Data>.Continuation
    private var receiver: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var closed = false
    private var sampleBytes = 0
    private var finishing = false
    public var partial: ((String) -> Void)?
    public var complete: ((String) -> Void)?
    public var failed: ((String) -> Void)?
    nonisolated public static func validateKey(_ key: String) throws {
        guard !key.isEmpty, key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw SailError("请在「语音与快捷键」中单独保存所选转写服务的密钥。")
        }
    }
    public init(key: String, policy: ListeningPolicy) throws {
        try Self.validateKey(key)
        let setup = try VoiceWire.setup(policy)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.urlCredentialStorage = nil
        cfg.timeoutIntervalForRequest = 16
        cfg.timeoutIntervalForResource = 70
        session = URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
        var request = URLRequest(url: VoiceWire.endpoint)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1_000_000
        let (frames, cursor) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(160))
        buffer = cursor
        socket.resume()
        receiver = Task { [weak self, socket] in
            do {
                try await socket.send(.string(setup))
                while !Task.isCancelled {
                    let packet = try await socket.receive()
                    let data: Data
                    switch packet {
                    case .string(let value): data = Data(value.utf8)
                    case .data(let raw): data = raw
                    @unknown default: throw SailError("无法解析语音事件。")
                    }
                    guard let self, !closed else { return }
                    switch try events.receive(data) {
                    case .ready: transmit(frames)
                    case .fragment(let draft): partial?(draft)
                    case .final(let result):
                        complete?(result)
                        close()
                        return
                    case .progress: break
                    }
                }
            } catch { self?.reject(error) }
        }
    }
    private func transmit(_ stream: AsyncStream<Data>) {
        sender = Task { [weak self, socket] in
            do {
                for await packet in stream {
                    try Task.checkCancellation()
                    try await socket.send(.string(VoiceWire.append(packet)))
                }
                guard let self, !closed, finishing else { return }
                try Task.checkCancellation()
                let completion = try events.commit()
                try await socket.send(.string(completion))
            } catch { self?.reject(error) }
        }
    }
    public func feed(_ data: Data) throws {
        guard !closed, !finishing else { throw CancellationError() }
        sampleBytes += data.count
        guard sampleBytes <= 50 * 2 * VoiceWire.rate, case .enqueued = buffer.yield(data) else {
            throw SailError("上传速度落后于录音，已中止整句。")
        }
    }
    public func commit() {
        guard !closed, !finishing else { return }
        finishing = true
        buffer.finish()
    }
    private func reject(_ error: Error) {
        guard !closed, !Task.isCancelled else { return }
        let message = (error as? SailError)?.message ?? "无法连接实时转写。请检查网络、密钥与模型权限。没有改用其他服务。"
        close()
        failed?(message)
    }
    public func close() {
        guard !closed else { return }
        closed = true
        buffer.finish()
        receiver?.cancel()
        sender?.cancel()
        receiver = nil
        sender = nil
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
