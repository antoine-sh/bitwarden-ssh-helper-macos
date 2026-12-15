import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Longest socket path accepted (macOS `sun_path` is 104 bytes including the NUL).
public let maxSocketPathLength = 103

public enum UnixSocketError: Error, Equatable {
    case pathTooLong
}

public enum UnixSocket {
    /// Binds a listening socket at `path`, replacing a stale file. The parent directory must exist.
    public static func listen(path: String) throws -> Int32 {
        var address = try socketAddress(path)
        let fd = try makeSocket()
        do {
            if unlink(path) != 0 && errno != ENOENT { throw posixError() }
            try withSockaddr(&address) { if bind(fd, $0, $1) != 0 { throw posixError() } }
            if chmod(path, 0o600) != 0 { throw posixError() }
            if posixListen(fd, 16) != 0 { throw posixError() }
            return fd
        } catch {
            _ = close(fd)
            throw error
        }
    }

    /// Blocks until a client connects; returns its descriptor.
    public static func accept(_ fd: Int32) throws -> Int32 {
        while true {
            let client = posixAccept(fd)
            if client >= 0 { return client }
            if errno != EINTR { throw posixError() }
        }
    }

    public static func connect(path: String) throws -> Int32 {
        var address = try socketAddress(path)
        let fd = try makeSocket()
        do {
            try withSockaddr(&address) { if posixConnect(fd, $0, $1) != 0 { throw posixError() } }
            return fd
        } catch {
            _ = close(fd)
            throw error
        }
    }

    private static func makeSocket() throws -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        if fd < 0 { throw posixError() }
        return fd
    }

    private static func socketAddress(_ path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.count <= maxSocketPathLength else { throw UnixSocketError.pathTooLong }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        return address
    }

    private static func withSockaddr(_ address: inout sockaddr_un,
                                     _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

// The C functions, reachable here without clashing with `UnixSocket`'s method names.
private func posixListen(_ fd: Int32, _ backlog: Int32) -> Int32 { listen(fd, backlog) }
private func posixAccept(_ fd: Int32) -> Int32 { accept(fd, nil, nil) }
private func posixConnect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    connect(fd, address, length)
}

private func posixClose(_ fd: Int32) -> Int32 { close(fd) }
/// Writing to a closed peer fails with EPIPE instead of raising SIGPIPE
/// (MSG_NOSIGNAL here, SO_NOSIGPIPE on Darwin).
private func posixSend(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    send(fd, bytes, count, 0)
    #else
    send(fd, bytes, count, Int32(MSG_NOSIGNAL))
    #endif
}

private func posixError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

/// A `MessageChannel` over a connected stream socket. Reads and writes block on two private
/// serial queues, so a `send` can complete while a `receive` is waiting.
public final class FDChannel: MessageChannel, @unchecked Sendable {
    private let fd: Int32
    private let readQueue = DispatchQueue(label: "FDChannel.read")
    private let writeQueue = DispatchQueue(label: "FDChannel.write")
    private let lock = NSLock()
    private var closed = false
    /// Bytes read but not yet decoded. Touched only on `readQueue`.
    private var buffer = Data()

    public init(fd: Int32) {
        self.fd = fd
        #if canImport(Darwin)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private var isClosed: Bool { lock.withLock { closed } }

    public func receive() async throws -> AgentFrame? {
        try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                continuation.resume(with: Result { try self.readFrame() })
            }
        }
    }

    public func send(_ frame: AgentFrame) async throws {
        let bytes = [UInt8](Wire.encode(frame))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                continuation.resume(with: Result { try self.writeAll(bytes) })
            }
        }
    }

    /// Wakes any blocked read or write, then releases the descriptor once both queues are idle.
    public func close() {
        let first = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        _ = shutdown(fd, Int32(SHUT_RDWR))
        let fd = self.fd
        let writeQueue = self.writeQueue
        readQueue.async {
            writeQueue.async { _ = posixClose(fd) }
        }
    }

    private func readFrame() throws -> AgentFrame? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let frame = try Wire.decode(from: &buffer) { return frame }
            if isClosed { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                return nil
            } else if errno != EINTR {
                if isClosed { return nil }
                throw posixError()
            }
        }
    }

    private func writeAll(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            if isClosed { throw POSIXError(.EPIPE) }
            let written = bytes.withUnsafeBytes { raw in
                posixSend(fd, raw.baseAddress! + offset, bytes.count - offset)
            }
            if written >= 0 {
                offset += written
            } else if errno != EINTR {
                throw posixError()
            }
        }
    }
}
