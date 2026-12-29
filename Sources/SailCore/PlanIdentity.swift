import CryptoKit
import Foundation
import Security

/// A public native OAuth client with a per-installation host and per-registration client IDs.
/// All identity endpoints are pinned to the OpenAI issuer; model endpoint preferences are separate.
public enum PlanOrigin {
    public static let issuer = "https://auth.openai.com"
    public static let resource = "https://api.openai.com/v1"
    public static let authorization = URL(string: issuer + "/api/accounts/authorize")!
    public static let exchange = URL(string: issuer + "/api/accounts/oauth/token")!
    public static let revoke = URL(string: issuer + "/api/accounts/oauth/revoke")!
    public static let discovery = URL(string: issuer + "/.well-known/openid-configuration")!
    public static let jwks = URL(string: issuer + "/.well-known/jwks.json")!
    public static let catalog = URL(string: resource + "/models")!
    public static let usage = URL(string: "https://chatgpt.com/settings/usage")!
    public static let provision = "dynamic_agent_client"
    public static let permission = "chatgpt.tokens.use.direct"
    public static let scopes = "openid profile email offline_access resource.invoke " + permission
    public static let returnPath = "/auth/callback"

    public static func form(_ map: [String: String]) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encoded(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        }
        return map.keys.sorted().map { encoded($0) + "=" + encoded(map[$0] ?? "") }.joined(separator: "&")
    }
}
extension Data {
    var base64url: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(urlEncoded base: String) {
        guard !base.isEmpty, base.utf8.count < 80000,
            base.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        let standard = base.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4))
    }
}

public struct SignInAttempt: Sendable {
    public struct Receipt: Sendable, Equatable {
        public let client: String
        public let code: String
    }
    public let redirect: String
    public let state: String
    public let nonce: String
    public let host: String
    private let proof: String
    private let client: String?
    private let hint: String?
    public let consent: Bool
    public init(port: UInt16, host: String, client: String? = nil, idHint: String? = nil, consent: Bool = false) throws
    {
        guard port != 0, host.hasPrefix("urn:uuid:"), UUID(uuidString: String(host.dropFirst(9))) != nil,
            client != PlanOrigin.provision, client?.isEmpty != true
        else { throw SailError("登录参数不完整。") }
        self.redirect = "http://127.0.0.1:\(port)" + PlanOrigin.returnPath
        self.state = try Self.entropy()
        self.nonce = try Self.entropy()
        self.proof = try Self.entropy()
        self.client = client
        self.host = host
        self.hint = idHint
        self.consent = consent
    }
    private static func entropy() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw SailError("无法安全启动登录流程。")
        }
        return Data(bytes).base64url
    }
    public func url() throws -> URL {
        var query = [
            "client_id": client ?? PlanOrigin.provision,
            "response_type": "code", "redirect_uri": redirect,
            "state": state, "nonce": nonce, "ext_agent_host_id": host,
            "code_challenge_method": "S256", "code_challenge": Data(SHA256.hash(data: Data(proof.utf8))).base64url,
            "scope": PlanOrigin.scopes, "resource": PlanOrigin.resource,
        ]
        if client == nil { query["agent_name_hint"] = "声帆 VoxSail" } else if let hint { query["id_token_hint"] = hint }
        if consent { query["prompt"] = "consent" }
        guard var components = URLComponents(url: PlanOrigin.authorization, resolvingAgainstBaseURL: false) else {
            throw SailError("登录服务地址无效。")
        }
        components.percentEncodedQuery = PlanOrigin.form(query)
        guard let url = components.url else { throw SailError("无法建立授权地址。") }
        return url
    }

    /// nil is unrelated traffic (for example a favicon or an expired callback). It should
    /// neither complete nor abort the pending transaction.
    public func parse(_ raw: String) throws -> Receipt? {
        guard let parts = URLComponents(string: raw), parts.scheme == "http", parts.host == "127.0.0.1",
            parts.path == PlanOrigin.returnPath, parts.fragment == nil, parts.user == nil, parts.password == nil,
            raw.hasPrefix(redirect + "?"), let items = parts.queryItems
        else { return nil }
        let states = items.filter { $0.name == "state" }
        guard states.count == 1, states[0].value == state else { return nil }
        guard Set(items.map(\.name)).count == items.count else { throw SailError("登录回调参数重复。") }
        func field(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        if let iss = field("iss"), iss != PlanOrigin.issuer { throw SailError("登录服务身份不符。") }
        if field("error") != nil { throw SailError("没有完成授权，原账号保持不变。") }
        guard let assignedClient = field("client_id") ?? client, assignedClient != PlanOrigin.provision,
            (1...256).contains(assignedClient.utf8.count),
            assignedClient.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
            client == nil || client == assignedClient,
            let code = field("code"), (1...8192).contains(code.utf8.count), !code.contains(where: \.isWhitespace)
        else {
            throw SailError("登录回调与本次注册不匹配。")
        }
        return Receipt(client: assignedClient, code: code)
    }
    public func fields(for receipt: Receipt) -> [String: String] {
        [
            "grant_type": "authorization_code", "client_id": receipt.client, "code": receipt.code,
            "code_verifier": proof, "redirect_uri": redirect, "resource": PlanOrigin.resource,
        ]
    }
}

public struct PlanIdentity: Sendable, Equatable {
    public let subject: String
    public let email: String?
}

public enum IdentityProof {
    private typealias Map = [String: Any]
    private static var invalid: SailError { SailError("登录身份校验未通过，未保存新凭据。") }
    public static func verify(
        _ compact: String, keys: Data, client: String, nonce: String?,
        subject: String?, now: Date = Date()
    ) throws -> PlanIdentity {
        guard compact.utf8.count < 80000, keys.count < 1_000_000 else { throw invalid }
        let parts = compact.components(separatedBy: ".")
        guard parts.count == 3, let header = Data(urlEncoded: parts[0]), let claims = Data(urlEncoded: parts[1]),
            let signature = Data(urlEncoded: parts[2]),
            let options = try? JSONSerialization.jsonObject(with: header) as? Map,
            options["alg"] as? String == "RS256", options["crit"] == nil,
            let identifier = options["kid"] as? String, !identifier.isEmpty,
            let table = try? JSONSerialization.jsonObject(with: keys) as? Map, let all = table["keys"] as? [Map]
        else { throw invalid }
        let matching = all.filter { ($0["kid"] as? String) == identifier }
        guard matching.count == 1, let jwk = matching.first, jwk["kty"] as? String == "RSA",
            jwk["use"] == nil || jwk["use"] as? String == "sig",
            jwk["alg"] == nil || jwk["alg"] as? String == "RS256",
            let modulus = Data(urlEncoded: jwk["n"] as? String ?? ""), (256...1024).contains(modulus.count),
            let exponent = Data(urlEncoded: jwk["e"] as? String ?? ""), (1...8).contains(exponent.count)
        else { throw invalid }
        let publicBytes = sequence(integer(modulus) + integer(exponent), type: 0x30)
        let attributes =
            [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        let message = Data((parts[0] + "." + parts[1]).utf8)
        guard let key = SecKeyCreateWithData(publicBytes as CFData, attributes, nil),
            SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, signature as CFData, nil),
            let payload = try? JSONSerialization.jsonObject(with: claims) as? Map
        else { throw invalid }
        let aud = (payload["aud"] as? [String]) ?? [payload["aud"] as? String ?? ""]
        let azp = payload["azp"] as? String
        let timestamp = now.timeIntervalSince1970
        guard payload["iss"] as? String == PlanOrigin.issuer, aud.contains(client),
            azp == nil || azp == client, aud.count <= 1 || azp == client,
            let sub = payload["sub"] as? String, !sub.trimmed.isEmpty, subject == nil || subject == sub,
            let expiration = payload["exp"] as? Double, expiration > timestamp,
            let issued = payload["iat"] as? Double, issued <= timestamp + 60, issued < expiration,
            (payload["nbf"] as? Double ?? 0) <= timestamp + 30,
            nonce == nil || payload["nonce"] as? String == nonce
        else { throw invalid }
        return PlanIdentity(subject: sub, email: payload["email"] as? String)
    }
    // Security.framework accepts a DER-encoded RSA public key. Only encode data from the
    // pinned issuer's JWKS, never a URL or a key supplied inside the incoming token.
    private static func integer(_ bytes: Data) -> Data {
        let positive = (bytes.first ?? 0) >= 128 ? Data([0]) + bytes : bytes
        return sequence(positive, type: 0x02)
    }
    private static func sequence(_ bytes: Data, type: UInt8) -> Data {
        var out = Data([type])
        if bytes.count < 128 {
            out.append(UInt8(bytes.count))
        } else if bytes.count <= 255 {
            out.append(contentsOf: [0x81, UInt8(bytes.count)])
        } else {
            out.append(contentsOf: [0x82, UInt8(bytes.count >> 8), UInt8(bytes.count & 255)])
        }
        return out + bytes
    }
}
