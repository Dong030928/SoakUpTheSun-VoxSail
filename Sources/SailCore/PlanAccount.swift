import Foundation

public struct PlanModel: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
}
public struct PlanAccount: Codable, Sendable, Identifiable {
    public let id: UUID
    public let client: String
    public let host: String
    public let ordinal: Int
    public private(set) var subject: String?
    public private(set) var email: String?
    public private(set) var access: String?
    public private(set) var refresh: String?
    public private(set) var hint: String?
    public private(set) var permissions: Set<String> = []
    public private(set) var expires: Date?
    public private(set) var earliest: Date?
    public var signedIn: Bool { subject != nil && hint != nil }
    public var allowed: Bool {
        signedIn && access != nil && permissions.contains(PlanOrigin.permission)
            && permissions.contains("resource.invoke")
    }
    public var label: String {
        let user = email.flatMap { value -> String? in
            guard let at = value.firstIndex(of: "@"), let first = value.first else { return nil }
            return String(first) + "•••" + String(value[at...].prefix(45))
        }
        return "账号 \(ordinal)" + (user.map { " · " + $0 } ?? "")
    }
    public init(id: UUID = UUID(), client: String, host: String, ordinal: Int) {
        self.id = id
        self.client = client
        self.host = host
        self.ordinal = ordinal
    }
    public func valid(now: Date = Date()) -> Bool {
        guard allowed, let expires else { return false }
        let margin: Double = (earliest ?? .distantPast) > now ? 0 : 90
        return expires > now + margin
    }
    public mutating func signOut() {
        refresh = nil
        access = nil
        hint = nil
        permissions = []
        expires = nil
        earliest = nil
    }
    mutating func install(_ result: Tokens, verified: PlanIdentity?, renewal: Bool, now: Date) throws {
        if let verified, subject != nil && verified.subject != subject { throw SailError("账号身份有变化。") }
        guard renewal || verified != nil else { throw SailError("没有确认登录身份。") }
        let scopes = result.scope.map { Set($0.split(separator: " ").map(String.init)) } ?? (renewal ? permissions : [])
        if !renewal || result.idToken != nil {
            guard verified != nil, result.idToken?.isEmpty == false else { throw SailError("没有收到可校验的身份凭据。") }
        }
        guard !scopes.contains(PlanOrigin.permission) || result.tokenType?.lowercased() == "bearer" else {
            throw SailError("响应没有包含正确的令牌类型。")
        }
        guard
            !scopes.contains(PlanOrigin.permission)
                || (result.accessToken?.isEmpty == false && (result.expiresIn ?? 0) > 0)
        else {
            throw SailError("授权不完整，请重新连接。")
        }
        if renewal && (result.refreshToken ?? "").isEmpty { throw SailError("未收到替换凭据，请重新登录。") }
        if let verified, let incoming = result.idToken {
            subject = verified.subject
            email = verified.email ?? email
            hint = incoming
        }
        permissions = scopes
        refresh = result.refreshToken
        access = result.accessToken
        expires = result.expiresIn.map { now + Double($0) }
        earliest = result.earliestRefreshAt?.date
    }
}

struct Tokens: Decodable {
    struct Moment: Decodable {
        let date: Date
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let t = try? c.decode(Double.self) {
                date = Date(timeIntervalSince1970: t)
                return
            }
            let text = try c.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let parsed = ISO8601DateFormatter().date(from: text) ?? fractional.date(from: text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid refresh date")
            }
            date = parsed
        }
    }
    enum CodingKeys: String, CodingKey {
        case scope
        case idToken = "id_token"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case earliestRefreshAt = "earliest_refresh_at"
    }
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    var tokenType: String?
    var scope: String?
    var expiresIn: Int?
    var earliestRefreshAt: Moment?
}

public struct PlanAccountError: LocalizedError, Sendable {
    private enum Issue: Sendable { case unavailable, rejectedCode, obsolete, configuration }
    private let issue: Issue
    public var obsolete: Bool { issue == .obsolete }
    init(obsolete: Bool) { issue = obsolete ? .obsolete : .unavailable }
    private init(_ issue: Issue) { self.issue = issue }
    public var errorDescription: String? {
        switch issue {
        case .unavailable: "授权服务暂时不可用，请稍后重试。"
        case .rejectedCode: "本次登录授权已失效，请重新发起登录。"
        case .obsolete: "登录已过期或被撤销，请重新连接所选账号。"
        case .configuration: "授权服务未接受当前客户端或权限范围，请检查登录配置。"
        }
    }

    // These are provider identifiers. Never search descriptions, HTML,
    // nested causes or user-controlled text for words that could sign out
    // a valid account. Only the refresh exchange can retire a stored grant.
    static func exchange(status: Int, data: Data, refreshing: Bool) -> Self {
        guard [400, 401, 403, 422].contains(status),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Self(.unavailable)
        }
        let envelope = body["error"] as? [String: Any]
        let reason = (body["error"] as? String) ?? (envelope?["code"] as? String) ?? (envelope?["type"] as? String)
        switch reason?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "invalid_grant", "token_expired", "invalid_refresh_token", "refresh_token_expired",
             "refresh_token_invalidated", "refresh_token_reused", "refresh_token_revoked":
            return Self(refreshing ? .obsolete : .rejectedCode)
        case "invalid_client", "unauthorized_client", "invalid_scope", "unsupported_grant_type":
            return Self(.configuration)
        default: return Self(.unavailable)
        }
    }
}
public final class IdentityClient: @unchecked Sendable {
    private let session: URLSession
    public convenience init() { self.init(protocols: nil) }
    init(protocols: [AnyClass]?) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 38
        if let protocols { config.protocolClasses = protocols }
        self.session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    public func verifyConfiguration() async throws {
        let bytes = try await request(PlanOrigin.discovery)
        guard let doc = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw SailError("无法读取官方授权配置。")
        }
        guard doc["issuer"] as? String == PlanOrigin.issuer,
            doc["authorization_endpoint"] as? String == PlanOrigin.authorization.absoluteString,
            doc["token_endpoint"] as? String == PlanOrigin.exchange.absoluteString,
            doc["jwks_uri"] as? String == PlanOrigin.jwks.absoluteString,
            doc["revocation_endpoint"] as? String == PlanOrigin.revoke.absoluteString
        else {
            throw SailError("官方授权地址发生变化，已停止连接。请先更新应用。")
        }
    }
    public func redeem(_ receipt: SignInAttempt.Receipt, attempt: SignInAttempt, account: PlanAccount) async throws
        -> PlanAccount
    {
        guard account.client == receipt.client, account.host == attempt.host else { throw SailError("注册记录不匹配。") }
        return try await renew(account, fields: attempt.fields(for: receipt), nonce: attempt.nonce)
    }
    public func renew(_ account: PlanAccount) async throws -> PlanAccount {
        guard account.allowed, let token = account.refresh else { throw PlanAccountError(obsolete: true) }
        if let earliest = account.earliest, earliest > Date() { throw SailError("暂时无法续期，请稍后再试。") }
        let fields = [
            "grant_type": "refresh_token", "refresh_token": token, "client_id": account.client,
            "resource": PlanOrigin.resource,
        ]
        return try await renew(account, fields: fields, nonce: nil)
    }
    private func renew(_ account: PlanAccount, fields: [String: String], nonce: String?) async throws -> PlanAccount {
        let data = try await request(PlanOrigin.exchange, fields: fields)
        guard let result = try? JSONDecoder().decode(Tokens.self, from: data) else { throw SailError("无法解析登录结果。") }
        var checked: PlanIdentity?
        if let token = result.idToken {
            let keys = try await request(PlanOrigin.jwks)
            checked = try IdentityProof.verify(
                token, keys: keys, client: account.client, nonce: nonce, subject: account.subject)
        }
        var fresh = account
        try fresh.install(result, verified: checked, renewal: nonce == nil, now: Date())
        return fresh
    }
    public func revoke(_ account: PlanAccount) async -> Bool {
        guard let refresh = account.refresh else { return !account.signedIn }
        let fields = ["token": refresh, "token_type_hint": "refresh_token", "client_id": account.client]
        for i in 0..<2 {
            do {
                if i > 0 { try await Task.sleep(for: .milliseconds(650)) }
                _ = try await request(PlanOrigin.revoke, fields: fields)
                return true
            } catch {
                if Task.isCancelled { break }
            }
        }
        return false
    }
    public func models(token: String) async throws -> [PlanModel] {
        let data = try await request(PlanOrigin.catalog, bearer: token)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let list = root["models"] as? [[String: Any]]
        else { throw SailError("账号未返回可选的订阅模型。") }
        var seen = Set<String>()
        let models = list.compactMap { raw -> PlanModel? in
            guard raw["visibility"] as? String == "list", let slug = raw["slug"] as? String, !slug.trimmed.isEmpty,
                let name = raw["display_name"] as? String, seen.insert(slug).inserted
            else { return nil }
            return PlanModel(id: slug, name: name)
        }
        guard !models.isEmpty else { throw SailError("当前账号没有可用模型，请检查工作区和授权范围。") }
        return models
    }

    private func request(_ url: URL, fields: [String: String]? = nil, bearer: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        if let fields {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(PlanOrigin.form(fields).utf8)
        }
        if let bearer {
            guard url == PlanOrigin.catalog, bearer.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw SailError("登录凭据无效。")
            }
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (bytes, response): (Data, URLResponse)
        do { (bytes, response) = try await session.data(for: request) } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SailError("连接账号服务失败，未切换到其他计费方式。")
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url, bytes.count < 3_000_000 else {
            throw SailError("登录响应无效。")
        }
        guard http.statusCode == 200 else {
            if url == PlanOrigin.exchange {
                throw PlanAccountError.exchange(status: http.statusCode, data: bytes,
                                                refreshing: fields?["grant_type"] == "refresh_token")
            }
            throw StatusFailure(http.statusCode)
        }
        return bytes
    }
}
