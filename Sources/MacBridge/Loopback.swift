import Foundation
import Network
import SailCore

/// A single-use native app callback. Listen only at 127.0.0.1 on a random port,
/// accept only an exact Host/path and a matching pending OAuth state, then tear down.
@MainActor public final class Loopback {
    private let listener: NWListener
    private var clients: [UUID: NWConnection] = [:]
    private var startup: CheckedContinuation<UInt16, Error>?
    private var result: CheckedContinuation<SignInAttempt.Receipt, Error>?
    private var timeout: Task<Void, Never>?
    private var attempt: SignInAttempt?
    private var closed = false
    private var starting = false
    public init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = false
        listener = try NWListener(using: params)
    }
    public func start() async throws -> UInt16 {
        guard !starting && !closed else { throw SailError("本次登录已启动或结束。") }
        starting = true
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startup = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, !self.closed else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener.port else {
                                self.cancel(SailError("没有取得登录端口。"))
                                return
                            }
                            let action = self.startup
                            self.startup = nil
                            action?.resume(returning: port.rawValue)
                        case .failed, .cancelled: self.cancel(SailError("登录回调服务没有启动。"))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    Task { @MainActor in self?.connect(conn) }
                }
                listener.start(queue: .main)
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.cancel(SailError("登录等待已超时，请重新开始。"))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }
    public func receive(_ request: SignInAttempt, open: @escaping @MainActor (URL) -> Bool) async throws
        -> SignInAttempt.Receipt
    {
        try Task.checkCancellation()
        guard !closed, result == nil, startup == nil, let port = listener.port,
            request.redirect == "http://127.0.0.1:\(port.rawValue)" + PlanOrigin.returnPath
        else { throw SailError("登录端口已失效。") }
        attempt = request
        let url = try request.url()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                result = continuation
                if !open(url) { cancel(SailError("未能打开默认浏览器。")) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    public func cancel(_ error: Error = CancellationError()) {
        guard !closed else { return }
        closed = true
        attempt = nil
        timeout?.cancel()
        timeout = nil
        listener.cancel()
        for conn in clients.values { conn.cancel() }
        clients.removeAll()
        let boot = startup
        let callback = result
        startup = nil
        result = nil
        boot?.resume(throwing: error)
        callback?.resume(throwing: error)
    }

    private func connect(_ conn: NWConnection) {
        guard !closed, clients.count < 6, case .hostPort(.ipv4(let ip), _) = conn.endpoint, ip == .loopback else {
            conn.cancel()
            return
        }
        let id = UUID()
        clients[id] = conn
        conn.start(queue: .main)
        read(id, accumulated: Data())
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.clients.removeValue(forKey: id)?.cancel()
        }
    }
    private func read(_ id: UUID, accumulated: Data) {
        guard let conn = clients[id] else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.clients[id] != nil else { return }
                guard error == nil, let data, !data.isEmpty, accumulated.count + data.count <= 24576 else {
                    self.clients.removeValue(forKey: id)?.cancel()
                    return
                }
                let bytes = accumulated + data
                if bytes.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.process(id, raw: bytes)
                } else if !done {
                    self.read(id, accumulated: bytes)
                } else {
                    self.clients.removeValue(forKey: id)?.cancel()
                }
            }
        }
    }
    static func inspect(_ request: Data, port: UInt16, attempt: SignInAttempt) throws -> SignInAttempt.Receipt? {
        guard request.count <= 24576, let raw = String(data: request, encoding: .utf8), raw.hasSuffix("\r\n\r\n") else {
            return nil
        }
        let header = raw.components(separatedBy: "\r\n")
        let lines = header.first?.split(separator: " ").map(String.init) ?? []
        let hosts = header.filter { $0.lowercased().hasPrefix("host:") }
        guard lines.count == 3, lines[0] == "GET", lines[1].hasPrefix(PlanOrigin.returnPath + "?"),
            lines[2] == "HTTP/1.1", hosts.count == 1, String(hosts[0].dropFirst(5)).trimmed == "127.0.0.1:\(port)"
        else { return nil }
        return try attempt.parse("http://127.0.0.1:\(port)" + lines[1])
    }
    private func process(_ id: UUID, raw: Data) {
        guard let conn = clients.removeValue(forKey: id), let port = listener.port, let attempt, !closed else { return }
        let outcome: Result<SignInAttempt.Receipt, Error>?
        do { outcome = try Self.inspect(raw, port: port.rawValue, attempt: attempt).map { .success($0) } } catch {
            outcome = .failure(error)
        }
        let line = outcome == nil ? "404 Not Found" : "200 OK"
        let body = outcome == nil ? "此地址已失效。" : "声帆已收到浏览器回复。请回到声帆查看授权结果，可以关闭此页。"
        let http =
            "HTTP/1.1 " + line
            + "\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
            + body
        conn.send(
            content: Data(http.utf8), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in conn.cancel() })
        guard let outcome else { return }
        let callback = result
        result = nil
        cancel()
        callback?.resume(with: outcome)
    }
}
