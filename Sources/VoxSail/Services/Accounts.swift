import AppKit
import Foundation
import MacBridge
import SailCore

@MainActor final class Accounts: ObservableObject {
    struct Badge: Identifiable {
        let id: UUID
        let label: String
        let signed: Bool
        let entitled: Bool
    }
    @Published private(set) var rows = [Badge]()
    @Published private(set) var catalog = [PlanModel]()
    @Published private(set) var id: UUID?
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var authenticating = false
    @Published private(set) var failed = false
    @Published var welcome = false
    private let preview: Bool
    private let client = IdentityClient()
    private let store = Secrets()
    private var index: [UUID]
    private var pending: Task<Void, Never>?
    private var generation = UUID()
    private var refresh = [UUID: Task<PlanAccount, Error>]()
    private var resolved = [UUID: PlanAccount]()
    private let prefs = UserDefaults.standard
    private static let indexKey = "voxsail.plan.index"
    private static let hostKey = "voxsail.plan.installation"
    private static let welcomeKey = "voxsail.plan.onboarding"
    var onChange: (() -> Void)?
    var current: Badge? { rows.first { $0.id == id } }
    init(preview: Bool) {
        self.preview = preview
        index =
            preview
            ? [] : (UserDefaults.standard.stringArray(forKey: Self.indexKey) ?? []).compactMap(UUID.init(uuidString:))
    }
    private func scope(_ id: UUID) -> String { "plan/" + id.uuidString }
    private func host() -> String {
        if let saved = prefs.string(forKey: Self.hostKey) { return saved }
        let generated = "urn:uuid:" + UUID().uuidString.lowercased()
        prefs.set(generated, forKey: Self.hostKey)
        return generated
    }
    private func updateRows() {
        rows = index.compactMap { key in
            guard let record = resolved[key] else { return nil }
            return Badge(id: record.id, label: record.label, signed: record.signedIn, entitled: record.allowed)
        }
    }
    private func load(_ key: UUID) async throws -> PlanAccount {
        if let entry = resolved[key] { return entry }
        guard !preview, index.contains(key) else { throw SailError("请先选择并登录 ChatGPT 账号。") }
        let string = try await store.get(scope(key))
        guard let account = try? JSONDecoder().decode(PlanAccount.self, from: Data(string.utf8)),
            account.id == key, account.host == host()
        else { throw SailError("无法读取该账号的本机登录记录。请重新授权。") }
        resolved[key] = account
        return account
    }
    private func save(_ account: PlanAccount) async throws {
        guard !preview else { return }
        let encoded = String(decoding: try JSONEncoder().encode(account), as: UTF8.self)
        try await store.set(encoded, for: scope(account.id))
        if !index.contains(account.id) {
            index.append(account.id)
            prefs.set(index.map(\.uuidString), forKey: Self.indexKey)
        }
        resolved[account.id] = account
        updateRows()
    }
    func browse(_ selection: UUID?) {
        guard !preview else { return }
        perform("正在读取已保存的账号…") { [self] in
            for key in index { _ = try await load(key) }
            try Task.checkCancellation()
            updateRows()
            id = selection ?? rows.first?.id
            catalog = []
            message = rows.isEmpty ? "用浏览器注册声帆，只需授权一次。" : "选择一个账号，再读取可用模型。"
        }
    }
    func choose(_ key: UUID) {
        guard !busy else { return }
        id = key
        catalog = []
        failed = false
        message = current?.entitled == true ? "请读取这个账号的可用模型。" : "此账号需要授权后才能使用订阅。"
    }
    func signIn(new: Bool) {
        guard !preview else { return }
        let selected = new ? nil : id
        perform("准备浏览器授权…", login: true) { [self] in
            let prior: PlanAccount?
            if let selected { prior = try await load(selected) } else { prior = nil }
            try await client.verifyConfiguration()
            try Task.checkCancellation()
            let bridge = try Loopback()
            defer { bridge.cancel() }
            let port = try await bridge.start()
            let session = try SignInAttempt(
                port: port, host: host(), client: prior?.client, idHint: prior?.hint,
                consent: prior?.signedIn == true && prior?.allowed != true)
            message = "请在默认浏览器完成登录。声帆不会读取其他应用的登录信息。"
            let receipt = try await bridge.receive(session, open: { NSWorkspace.shared.open($0) })
            try Task.checkCancellation()
            let local: PlanAccount
            if let prior {
                local = prior
            } else {
                if resolved.values.contains(where: { $0.client == receipt.client }) {
                    throw SailError("这个注册已经保存，请选择原账号重新连接。")
                }
                local = PlanAccount(client: receipt.client, host: session.host, ordinal: index.count + 1)
                // Preserve the issued registration even if the one-use authorization code expires.
                try await save(local)
            }
            let signed = try await client.redeem(receipt, attempt: session, account: local)
            try Task.checkCancellation()
            try await save(signed)
            id = signed.id
            catalog = []
            onChange?()
            NSApp.activate()
            guard signed.allowed else {
                message = "已登录，尚未取得使用订阅的权限。需要时可重新授权。"
                return
            }
            if !prefs.bool(forKey: Self.welcomeKey) {
                welcome = true
                prefs.set(true, forKey: Self.welcomeKey)
            }
            message = "已授权，正在读取账号可用的模型。"
            catalog = try await client.models(token: token(for: signed.id))
            message = "请选择模型并保存设置，订阅仅用于模型任务。"
        }
    }
    func refreshModels() {
        guard let key = id else { return }
        catalog = []
        perform("正在读取账号的模型…") { [self] in
            let list = try await client.models(token: token(for: key))
            try Task.checkCancellation()
            catalog = list
            message = "已读取 \(list.count) 个模型。"
        }
    }
    func token(for key: UUID) async throws -> String {
        guard !preview else { throw SailError("预览不可使用账号。") }
        let account = try await load(key)
        guard account.allowed else { throw SailError("所选账号未授权使用 ChatGPT 订阅。") }
        if account.valid(), let token = account.access { return token }
        let task: Task<PlanAccount, Error>
        if let work = refresh[key] {
            task = work
        } else {
            task = Task { [self] in
                defer { refresh.removeValue(forKey: key) }
                do {
                    let updated = try await client.renew(account)
                    try await save(updated)
                    return updated
                } catch let err as PlanAccountError where err.obsolete {
                    var cleared = account
                    cleared.signOut()
                    try await save(cleared)
                    throw err
                }
            }
            refresh[key] = task
        }
        let renewed = try await task.value
        try Task.checkCancellation()
        guard renewed.allowed, let final = renewed.access else { throw SailError("请重新授权 ChatGPT 订阅。") }
        return final
    }
    func signOut() {
        guard let key = id else { return }
        perform("正在结束登录…") { [self] in
            if let work = refresh[key] { _ = try? await work.value }
            var record = try await load(key)
            let ended = await client.revoke(record)
            record.signOut()
            resolved[key] = record
            try await save(record)
            onChange?()
            catalog = []
            message = ended ? "已退出，并保留此账号的注册以便下次登录。" : "已清除本机登录，远端撤销尚未确认。可前往 ChatGPT 设置断开连接。"
            failed = !ended
        }
    }
    private func perform(_ info: String, login: Bool = false, run: @escaping @MainActor () async throws -> Void) {
        guard !preview, !busy else { return }
        busy = true
        authenticating = login
        let marker = UUID()
        generation = marker
        message = info
        failed = false
        pending = Task { [weak self] in
            guard let self else { return }
            defer {
                if marker == generation {
                    busy = false
                    authenticating = false
                    pending = nil
                }
            }
            do { try await run() } catch {
                guard marker == generation else { return }
                message = error is CancellationError ? "登录已取消。" : error.localizedDescription
                failed = true
            }
        }
    }
    func cancel() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        if busy { message = "已取消等待。" }
        busy = false
        authenticating = false
    }
}
