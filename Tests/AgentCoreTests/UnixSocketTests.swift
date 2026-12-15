import XCTest
@testable import AgentCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class UnixSocketTests: XCTestCase {
    private var directory: URL!
    private var socketPath: String { directory.appendingPathComponent("a.sock").path }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Listens, connects and accepts. Returns (server end, client end) channels.
    private func connectedPair() throws -> (FDChannel, FDChannel) {
        let listener = try UnixSocket.listen(path: socketPath)
        defer { _ = close(listener) }
        let clientFD = try UnixSocket.connect(path: socketPath)
        let serverFD = try UnixSocket.accept(listener)
        return (FDChannel(fd: serverFD), FDChannel(fd: clientFD))
    }

    func testListenConnectRoundTrip() async throws {
        let (server, client) = try connectedPair()
        defer { server.close() }
        let frame = AgentFrame(type: 11, payload: Data())
        try await client.send(frame)
        let received = try await server.receive()
        XCTAssertEqual(received, frame)
        client.close()
        let afterClose = try await server.receive()
        XCTAssertNil(afterClose)
    }

    func testListenReplacesStaleSocketAndSetsMode() throws {
        XCTAssertTrue(FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8)))
        let listener = try UnixSocket.listen(path: socketPath)
        defer { _ = close(listener) }
        let attributes = try FileManager.default.attributesOfItem(atPath: socketPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testPathTooLong() {
        let path = "/tmp/" + String(repeating: "x", count: 115)
        XCTAssertEqual(path.count, 120)
        XCTAssertThrowsError(try UnixSocket.listen(path: path)) { error in
            XCTAssertEqual(error as? UnixSocketError, .pathTooLong)
        }
        XCTAssertThrowsError(try UnixSocket.connect(path: path)) { error in
            XCTAssertEqual(error as? UnixSocketError, .pathTooLong)
        }
    }

    func testFrameSplitAcrossWrites() async throws {
        let listener = try UnixSocket.listen(path: socketPath)
        defer { _ = close(listener) }
        let clientFD = try UnixSocket.connect(path: socketPath)
        defer { _ = close(clientFD) }
        let server = FDChannel(fd: try UnixSocket.accept(listener))
        defer { server.close() }
        let frame = AgentFrame(type: 13, payload: Data("hello".utf8))
        let bytes = [UInt8](Wire.encode(frame))
        XCTAssertEqual(write(clientFD, bytes, 3), 3)
        let reading = Task { try await server.receive() }
        try await Task.sleep(for: .milliseconds(20))
        let rest = Array(bytes[3...])
        XCTAssertEqual(write(clientFD, rest, rest.count), rest.count)
        let received = try await reading.value
        XCTAssertEqual(received, frame)
    }

    func testOversizedFrameIsRethrown() async throws {
        let listener = try UnixSocket.listen(path: socketPath)
        defer { _ = close(listener) }
        let clientFD = try UnixSocket.connect(path: socketPath)
        defer { _ = close(clientFD) }
        let server = FDChannel(fd: try UnixSocket.accept(listener))
        defer { server.close() }
        let header: [UInt8] = [0x00, 0x10, 0x00, 0x00, 11]
        XCTAssertEqual(write(clientFD, header, header.count), header.count)
        do {
            _ = try await server.receive()
            XCTFail("expected WireError")
        } catch {
            XCTAssertEqual(error as? WireError, .frameTooLarge(0x0010_0000))
        }
    }

    func testSendWhileReceiveInFlightOnSameEnd() async throws {
        let (server, client) = try connectedPair()
        defer { server.close(); client.close() }
        let pendingRead = Task { try await server.receive() }
        try await Task.sleep(for: .milliseconds(20))
        let frame = AgentFrame(type: 12, payload: Data([1, 2, 3]))
        try await server.send(frame)
        let received = try await client.receive()
        XCTAssertEqual(received, frame)
        try await client.send(.failure)
        let unblocked = try await pendingRead.value
        XCTAssertEqual(unblocked, .failure)
    }

    func testCloseWakesPendingReceive() async throws {
        let (server, client) = try connectedPair()
        defer { client.close() }
        let pendingRead = Task { try? await server.receive() }
        try await Task.sleep(for: .milliseconds(20))
        server.close()
        server.close()
        let result = await pendingRead.value
        XCTAssertNil(result)
        let afterClose = try? await server.receive()
        XCTAssertNil(afterClose)
    }

    func testSendAfterPeerClosedThrows() async throws {
        let (server, client) = try connectedPair()
        defer { server.close() }
        client.close()
        do {
            // A first write may still be buffered; keep writing until the kernel reports the closed peer.
            for _ in 0..<10 { try await server.send(AgentFrame(type: 14, payload: Data(count: 1024))) }
            XCTFail("expected send to throw")
        } catch {
            XCTAssertTrue(error is POSIXError, "\(error)")
        }
    }
}
