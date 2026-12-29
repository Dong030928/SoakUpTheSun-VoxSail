import Foundation

/// Voice credentials use a different scope from the screen planner, even for the same vendor.
public enum VoiceService: String, CaseIterable, Identifiable, Codable, Sendable {
    case openAI, deepSeek
    public var id: Self { self }
    public var title: String { self == .openAI ? "OpenAI 实时转写" : "DeepSeek 整句转写" }
    public var endpoint: URL {
        switch self {
        case .openAI: return VoiceWire.endpoint
        case .deepSeek: return URL(string: "https://api.deepseek.com/v1/tools/asr")!
        }
    }
    public var description: String {
        switch self {
        case .openAI: return VoiceWire.model + " · 录音时逐段上传音频，附带唤醒词和常用词。"
        case .deepSeek: return "松开快捷键后上传，长录音按停顿分段，最长 10 分钟。临时故障重试一次并计入语音用量。"
        }
    }
}

/// The completed utterance is sent from memory. Never create a temporary copy of the recording.
public enum FileTranscription {
    public static let pieceLimit = 110 * VoiceWire.rate * 2
    public static let maximum = 600 * VoiceWire.rate * 2

    static func pieces(_ raw: Data) throws -> [Data] {
        guard raw.count.isMultiple(of: 2), raw.count >= VoiceWire.rate / 5, raw.count <= maximum else {
            throw SailError("语音长度或格式异常，未上传。")
        }
        return try RecordingSegments.pieces(raw, limit: pieceLimit)
    }

    /// The PCM windows do not overlap. Repeating words may be intentional,
    /// so never deduplicate or rewrite an accepted part of a transcript.
    static func join(_ parts: [String]) -> String {
        func word(_ c: Character) -> Bool {
            if c.isASCII { return c.isLetter || c.isNumber }
            guard c.isLetter, let scalar = c.unicodeScalars.first else { return false }
            return scalar.value <= 0x024f || (0x1e00...0x1eff).contains(scalar.value)
        }
        func separator(_ result: String, _ next: Character) -> Bool {
            guard let prior = result.last else { return false }
            if word(prior) { return word(next) || "([{".contains(next) }
            guard word(next) else { return false }
            if prior == "." || prior == "," {
                if next.isNumber && result.dropLast().last?.isNumber == true { return false }
                if prior == "." {
                    let token = result.suffix(256).reversed().prefix { !$0.isWhitespace }
                    if token.contains("/") || token.contains("@") { return false }
                }
            }
            return ".,;:!?%)]}”".contains(prior)
        }

        var text = ""
        text.reserveCapacity(parts.reduce(0) { $0 + $1.utf8.count })
        for part in parts {
            let clean = part.trimmed
            guard let first = clean.first else { continue }
            if separator(text,first) { text.append(" ") }
            text += clean
        }
        return text
    }

    static func ordered(_ parts:[Data], transcribe:@escaping @Sendable (Data) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of:(Int,String).self) { group in
            for (i,piece) in parts.enumerated() {
                group.addTask {
                    try Task.checkCancellation()
                    return (i,try await transcribe(piece))
                }
            }
            var text = Array(repeating:"",count:parts.count)
            for try await (i,part) in group { text[i] = part }
            try Task.checkCancellation()
            let result = join(text)
            guard result.count <= 12_000 else { throw SailError("整句转写过长，未执行。") }
            return result
        }
    }

    private static func appendWave(_ raw: Data, to result: inout Data) throws {
        guard raw.count.isMultiple(of: 2), raw.count >= VoiceWire.rate / 5, raw.count <= pieceLimit else {
            throw SailError("语音太短、太长或不完整，录音没有提交。")
        }
        result.reserveCapacity(result.count + 44 + raw.count + 64)
        func string(_ s: String) { result.append(contentsOf: s.utf8) }
        func field<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
        }
        string("RIFF")
        field(UInt32(raw.count + 36))
        string("WAVEfmt ")
        field(UInt32(16))
        field(UInt16(1))
        field(UInt16(1))
        field(UInt32(VoiceWire.rate))
        field(UInt32(VoiceWire.rate * 2))
        field(UInt16(2))
        field(UInt16(16))
        string("data")
        field(UInt32(raw.count))
        result.append(raw)
    }

    static func wave(_ raw: Data) throws -> Data {
        var result = Data()
        try appendWave(raw, to:&result)
        return result
    }

    static func upload(_ raw: Data, key: String) throws -> URLRequest {
        try SpeechChannel.validateKey(key)
        let divider = "sail-" + UUID().uuidString
        var body = Data(
            "--\(divider)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"utterance.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
                .utf8)
        try appendWave(raw, to:&body)
        body.append(contentsOf: "\r\n--\(divider)--\r\n".utf8)
        var request = URLRequest(url: VoiceService.deepSeek.endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=" + divider, forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return request
    }

    static func transcript(_ data: Data) throws -> String {
        struct Speech: Decodable { let text: String }
        guard data.count <= 96_000,
            let message = try? JSONDecoder().decode(Speech.self, from: data),
            message.text.count <= 12_000,
            message.text.unicodeScalars.allSatisfy({ $0.value > 31 || [9, 10, 13].contains($0.value) })
        else {
            throw SailError("转写内容格式异常，本句没有执行。")
        }
        return message.text.trimmed
    }

    public typealias RetryMeter = @MainActor @Sendable (Int) throws -> Void
    public static func convert(_ raw: Data, key: String, onRetry:RetryMeter? = nil) async throws -> String {
        try await convert(raw, key:key, protocolClasses:nil, onRetry:onRetry)
    }
    static func convert(_ raw: Data, key: String, protocolClasses: [AnyClass]?, onRetry:RetryMeter? = nil) async throws -> String {
        try Task.checkCancellation()
        try SpeechChannel.validateKey(key)
        // VoiceInput's outer watchdog is 84 s. Reserve two seconds for
        // cancellation and returning the single, complete result.
        let deadline = ContinuousClock.now.advanced(by:.seconds(82))
        let slices = try pieces(raw)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = TimeInterval(attemptSeconds)
        config.timeoutIntervalForResource = TimeInterval(attemptSeconds)
        if let protocolClasses { config.protocolClasses = protocolClasses }
        let client = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        return try await ordered(slices) { piece in
            var request = try upload(piece,key:key)
            request.timeoutInterval = TimeInterval(attemptSeconds)
            do {
                return try await send(request, using:client, retryUntil:deadline)
            } catch let retry as Retryable {
                try await Task.sleep(for:retry.delay)
                try Task.checkCancellation()
                guard ContinuousClock.now.advanced(by:.seconds(attemptSeconds)) <= deadline else {
                    throw SailError("语音转写等待超时，本句没有执行。")
                }
                let second = VoiceWire.rate * 2
                try await onRetry?((piece.count + second - 1) / second)
                return try await send(request, using:client, retryUntil:nil)
            }
        }
    }

    private static let attemptSeconds = 40
    private struct Retryable: Error { let delay: Duration }

    /// Honour a server's backoff only if another complete attempt fits.
    /// Never spend the user's retry allocation just waiting for a deadline.
    static func retryDelay(after header: String?, available: Duration, now: Date = Date()) -> Duration? {
        var wait = 0.6
        if let header = header?.trimmed, !header.isEmpty {
            let requested: TimeInterval
            if header.utf8.allSatisfy({ (48...57).contains($0) }) {
                guard let n = Double(header), n.isFinite else { return nil }
                requested = n
            } else {
                let parser = DateFormatter()
                parser.locale = Locale(identifier:"en_US_POSIX")
                parser.timeZone = TimeZone(secondsFromGMT:0)
                parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                guard let date = parser.date(from:header) else { return nil }
                requested = date.timeIntervalSince(now)
            }
            guard requested <= 82 else { return nil }
            wait = max(wait,requested)
        }
        let delay = Duration.seconds(wait)
        return delay + .seconds(attemptSeconds) <= available ? delay : nil
    }

    private static func send(_ request: URLRequest, using client: URLSession,
                             retryUntil deadline: ContinuousClock.Instant?) async throws -> String {
        func retry(_ header: String? = nil) -> Retryable? {
            guard let deadline,
                  let delay = retryDelay(after:header, available:ContinuousClock.now.duration(to:deadline))
            else { return nil }
            return Retryable(delay:delay)
        }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await client.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw StatusFailure(302) }
            let status = http.statusCode
            if (status == 408 || status == 429 || (500...599).contains(status)),
               let wait = retry(http.value(forHTTPHeaderField:"Retry-After")) { throw wait }
            guard (200..<300).contains(status) else { throw StatusFailure(status) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 96_000 else { throw SailError("转写响应过长，已丢弃。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try transcript(data)
        } catch let error as StatusFailure {
            try Task.checkCancellation()
            switch error.code {
            case 400, 413: throw SailError("DeepSeek 未接受语音格式或长度。")
            case 401, 403: throw SailError("DeepSeek 语音密钥或访问权限无效。")
            default: throw SailError("DeepSeek 语音请求失败（HTTP \(error.code)）。没有切换服务。")
            }
        } catch let wait as Retryable { throw wait }
        catch is CancellationError { throw CancellationError() }
        catch let error as SailError { throw error }
        catch {
            try Task.checkCancellation()
            if let link = error as? URLError,
               [.networkConnectionLost,.cannotConnectToHost,.timedOut,.notConnectedToInternet,.dnsLookupFailed,.cannotFindHost].contains(link.code),
               let wait = retry() { throw wait }
            throw SailError("未能完成 DeepSeek 转写，整句未执行。")
        }
    }
}
