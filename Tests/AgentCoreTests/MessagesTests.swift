import XCTest
@testable import AgentCore

final class MessagesTests: XCTestCase {
    func testParseSign() throws {
        var w = SSHWriter(); w.writeString(Data([0xAA])); w.writeString(Data("hello".utf8)); w.writeUInt32(2)
        XCTAssertEqual(try parseRequest(AgentFrame(type: 13, payload: w.data)),
                       .sign(keyBlob: Data([0xAA]), data: Data("hello".utf8), flags: 2))
    }

    func testTruncatedSignRequestThrows() {
        var w = SSHWriter(); w.writeString(Data([0xAA]))
        XCTAssertThrowsError(try parseRequest(AgentFrame(type: 13, payload: w.data)))
    }

    func testParseRequestIdentities() throws {
        XCTAssertEqual(try parseRequest(AgentFrame(type: 11, payload: Data())), .requestIdentities)
    }

    func testParseSessionBind() throws {
        var w = SSHWriter(); w.writeString(Data("session-bind@openssh.com".utf8))
        w.writeString(Data([1])); w.writeString(Data([2])); w.writeString(Data([3])); w.writeBool(true)
        XCTAssertEqual(try parseRequest(AgentFrame(type: 27, payload: w.data)),
                       .sessionBind(SessionBind(hostKey: Data([1]), sessionID: Data([2]), signature: Data([3]), isForwarding: true)))
    }

    func testUnknownExtensionIsOther() throws {
        var w = SSHWriter(); w.writeString(Data("query".utf8))
        XCTAssertEqual(try parseRequest(AgentFrame(type: 27, payload: w.data)), .other(type: 27))
    }

    func testAddIdentityIsOther() throws {
        XCTAssertEqual(try parseRequest(AgentFrame(type: 17, payload: Data())), .other(type: 17))
    }

    func testParseIdentitiesAnswer() throws {
        var w = SSHWriter(); w.writeUInt32(1); w.writeString(Data([9])); w.writeString(Data("GitHub".utf8))
        XCTAssertEqual(try parseIdentitiesAnswer(AgentFrame(type: 12, payload: w.data)),
                       [Identity(keyBlob: Data([9]), comment: "GitHub")])
    }

    func testIdentitiesAnswerWrongTypeThrows() {
        XCTAssertThrowsError(try parseIdentitiesAnswer(AgentFrame(type: 5, payload: Data()))) {
            XCTAssertEqual($0 as? WireError, .truncated)
        }
    }

    func testSSHSIGNamespace() {
        var w = SSHWriter(); w.writeString(Data("git".utf8))
        XCTAssertEqual(sshsigNamespace(Data("SSHSIG".utf8) + w.data), "git")
        XCTAssertNil(sshsigNamespace(Data("userauth-bytes".utf8)))
    }
}
