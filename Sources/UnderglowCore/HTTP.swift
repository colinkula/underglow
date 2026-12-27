// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Just enough HTTP for one small request per connection.
public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: [String]
    public let body: Data

    public static let largest = 8 * 1024
    public enum Parsed: Equatable { case needsMore, bad(APIError), ready(HTTPRequest) }

    public static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > largest ? .bad(APIError(413, "That request is too large.")) : .needsMore
        }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad(APIError(400, "That isn't a valid request.")) }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[1].hasPrefix("/"), first[2].hasPrefix("HTTP/1.") else { return .bad(APIError(400, "That isn't a valid request.")) }
        var length = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .bad(APIError(400, "That isn't a valid request.")) }
            let name = line[..<colon].lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Browsers can't reach a Unix socket. If something forwards one here anyway, say no.
            if name == "origin" { return .bad(APIError(403, "Web pages can't use Underglow.")) }
            if name == "transfer-encoding" { return .bad(APIError(411, "Send Content-Length.")) }
            if name == "content-length" {
                guard let n = Int(value), n >= 0 else { return .bad(APIError(400, "That isn't a valid request.")) }
                length = n
            }
        }
        guard length <= largest else { return .bad(APIError(413, "That request is too large.")) }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .needsMore }
        let path = first[1].dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return .ready(HTTPRequest(method: String(first[0]), path: path, body: Data(body.prefix(length))))
    }

    public static func response(_ status: Int, _ json: Data) -> Data {
        Data("HTTP/1.1 \(status) \(status < 300 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8) + json
    }
}

public struct Answer: Sendable {
    public let status: Int
    public let json: Data
    public init(_ status: Int, _ value: some Encodable) {
        self.status = status
        json = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
    }
}

/// Listens on a Unix socket that only this Mac user can open. There is no network port.
public final class SocketServer: @unchecked Sendable {
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Underglow/api.sock").path
    }

    private let path: String
    private let handle: @Sendable (HTTPRequest, @escaping @Sendable (Answer) -> Void) -> Void
    private let queue = DispatchQueue(label: "underglow.api", attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 16)
    private var source: DispatchSourceRead?

    public init(path: String = defaultPath, handle: @escaping @Sendable (HTTPRequest, @escaping @Sendable (Answer) -> Void) -> Void) {
        (self.path, self.handle) = (path, handle)
    }

    public func start() throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard chmod(folder, 0o700) == 0 else { throw POSIXError(.EPERM) }
        unlink(path)
        guard var address = SocketAddress.make(path) else { throw POSIXError(.ENAMETOOLONG) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { Darwin.close(fd); throw POSIXError(.EADDRINUSE) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "underglow.api.accept"))
        source.setEventHandler { [self] in
            while case let client = accept(fd, nil, nil), client >= 0 {
                guard slots.wait(timeout: .now()) == .success else { Darwin.close(client); continue }
                queue.async { self.serve(client) }
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }

    private func serve(_ fd: Int32) {
        let done: @Sendable (Answer) -> Void = { [self] answer in
            queue.async {
                SocketAddress.write(HTTPRequest.response(answer.status, answer.json), to: fd)
                Darwin.close(fd)
                self.slots.signal()
            }
        }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return done(Answer(403, ["error": "Not allowed."])) }
        SocketAddress.configure(fd, timeout: 2)
        let deadline = Date().addingTimeInterval(2)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0, Date() < deadline else { return done(Answer(408, ["error": "The request didn't arrive in time."])) }
            data.append(contentsOf: buffer[0..<n])
            switch HTTPRequest.parse(data) {
            case .needsMore: continue
            case .bad(let error): return done(Answer(error.status, ["error": error.message]))
            case .ready(let request): return handle(request, done)
            }
        }
    }
}

enum SocketAddress {
    static func make(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
    static func configure(_ fd: Int32, timeout: Double) {
        _ = fcntl(fd, F_SETFL, 0) // accepted sockets inherit non-blocking
        var on: Int32 = 1, wait = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1e6))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    }
    static func write(_ data: Data, to fd: Int32) {
        var rest = data[...]
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            if n <= 0 { return }
            rest = rest.dropFirst(n)
        }
    }
}

/// The other end, used by the command.
public enum SocketClient {
    /// nil when Underglow isn't running.
    public static func send(_ method: String, _ path: String, body: Data = Data(), socketPath: String = SocketServer.defaultPath, timeout: Double = 1) -> (status: Int, body: Data)? {
        guard var address = SocketAddress.make(socketPath) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        SocketAddress.configure(fd, timeout: timeout)
        guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 else { return nil }
        SocketAddress.write(Data("\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body, to: fd)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let n = read(fd, &buffer, buffer.count), n > 0 { data.append(contentsOf: buffer[0..<n]) }
        guard let end = data.range(of: Data("\r\n\r\n".utf8)), let head = String(data: data[..<end.lowerBound], encoding: .utf8),
              let status = head.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return nil }
        return (status, Data(data[end.upperBound...]))
    }
}
