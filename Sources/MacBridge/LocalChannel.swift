import Darwin
import Foundation

/// A bounded length precedes each payload. Polling permits cancellation
/// during model startup or an unresponsive inference call.
struct LocalChannel: Sendable {
    enum Failure: Error { case unavailable }
    let fd: Int32
    let deadline: Double
    init(_ fd: Int32, timeout: Double) throws {
        var address = sockaddr()
        var size = socklen_t(MemoryLayout<sockaddr>.size)
        var one: Int32 = 1
        let options = fcntl(fd, F_GETFL)
        guard getsockname(fd, &address, &size) == 0, Int32(address.sa_family) == AF_UNIX,
            options != -1, fcntl(fd, F_SETFL, options | O_NONBLOCK) != -1,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw Failure.unavailable }
        self.fd = fd
        deadline = ProcessInfo.processInfo.systemUptime + timeout
    }
    private func ready(_ flag: Int32) throws {
        var request = pollfd(fd: fd, events: Int16(flag), revents: 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            let n = Darwin.poll(&request, 1, 50)
            if n > 0 && Int32(request.revents) & flag != 0 { return }
            if n == 0 || (n < 0 && errno == EINTR) { continue }
            throw Failure.unavailable
        }
        throw Failure.unavailable
    }
    private func transmit(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            guard let p = bytes.baseAddress else { throw Failure.unavailable }
            var offset = 0
            while offset < bytes.count {
                try ready(POLLOUT)
                let n = Darwin.send(fd, p + offset, bytes.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Failure.unavailable }
                offset += n
            }
        }
    }
    func send(_ data: Data) throws {
        guard let n = UInt32(exactly: data.count), n > 0 else { throw Failure.unavailable }
        try transmit(withUnsafeBytes(of: n.bigEndian) { Data($0) })
        try transmit(data)
    }
    private func take(_ size: Int) throws -> Data {
        var result = Data(count: size)
        try result.withUnsafeMutableBytes { bytes in
            guard let p = bytes.baseAddress else { throw Failure.unavailable }
            var offset = 0
            while offset < size {
                try ready(POLLIN)
                let n = Darwin.recv(fd, p + offset, size - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Failure.unavailable }
                offset += n
            }
        }
        return result
    }
    func receive(limit: Int) throws -> Data {
        let size = try take(4).reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= limit else { throw Failure.unavailable }
        return try take(size)
    }
}
