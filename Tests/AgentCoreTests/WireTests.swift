import XCTest
@testable import AgentCore

final class WireTests: XCTestCase {
    func testEncodeDecodeRoundTrip() throws {
        let frame = AgentFrame(type: 13, payload: Data([1, 2, 3]))
        var buf = Wire.encode(frame)
        XCTAssertEqual(buf, Data([0, 0, 0, 4, 13, 1, 2, 3]))
        XCTAssertEqual(try Wire.decode(from: &buf), frame)
        XCTAssertTrue(buf.isEmpty)
    }

    func testDecodeIncompleteReturnsNil() throws {
        var buf = Data([0, 0, 0, 4, 13, 1])
        XCTAssertNil(try Wire.decode(from: &buf))
        XCTAssertEqual(buf.count, 6)
    }

    func testOversizedFrameThrows() {
        var buf = Data([0, 0x04, 0, 1])
        XCTAssertThrowsError(try Wire.decode(from: &buf)) {
            XCTAssertEqual($0 as? WireError, .frameTooLarge(262_145))
        }
    }

    func testZeroLengthFrameThrows() {
        var buf = Data([0, 0, 0, 0])
        XCTAssertThrowsError(try Wire.decode(from: &buf)) {
            XCTAssertEqual($0 as? WireError, .emptyFrame)
        }
    }

    func testReaderWriterRoundTrip() throws {
        var w = SSHWriter()
        w.writeString(Data("ab".utf8))
        w.writeUInt32(7)
        w.writeBool(true)
        var r = SSHReader(w.data)
        XCTAssertEqual(try r.readString(), Data("ab".utf8))
        XCTAssertEqual(try r.readUInt32(), 7)
        XCTAssertEqual(try r.readBool(), true)
        XCTAssertTrue(r.isAtEnd)
        XCTAssertThrowsError(try r.readByte())
    }
}
