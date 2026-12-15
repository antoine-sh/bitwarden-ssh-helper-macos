import XCTest
@testable import AgentCore

final class ProcArgsTests: XCTestCase {
    /// `KERN_PROCARGS2` layout: Int32 argc, exec path, NUL padding, argv strings, then env strings.
    func procArgs(argc: Int32, path: String, padding: Int, strings: [String]) -> [UInt8] {
        var bytes = withUnsafeBytes(of: argc) { Array($0) }
        bytes += Array(path.utf8) + [0] + Array(repeating: 0, count: padding)
        for s in strings { bytes += Array(s.utf8) + [0] }
        return bytes
    }

    func testParsesArgvAndIgnoresEnvironment() {
        let bytes = procArgs(argc: 3, path: "/usr/bin/ssh", padding: 5,
                             strings: ["ssh", "git@github.com", "git-upload-pack 'o/r.git'", "HOME=/Users/a"])
        XCTAssertEqual(parseProcArgs(bytes), ["ssh", "git@github.com", "git-upload-pack 'o/r.git'"])
    }

    func testTruncatedReturnsEmpty() {
        var bytes = procArgs(argc: 3, path: "/usr/bin/ssh", padding: 0, strings: ["ssh", "host", "git-upload-pack 'x'"])
        bytes.removeLast(3)
        XCTAssertEqual(parseProcArgs(bytes), [])
    }

    func testGarbageReturnsEmpty() {
        XCTAssertEqual(parseProcArgs([]), [])
        XCTAssertEqual(parseProcArgs([1, 0]), [])
        XCTAssertEqual(parseProcArgs(procArgs(argc: -1, path: "/x", padding: 0, strings: [])), [])
    }
}
