import XCTest
@testable import AgentCore

final class KnownHostsTests: XCTestCase {
    let key = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8)
    var b64: String { key.base64EncodedString() }

    func testFindsPlainHost() {
        XCTAssertEqual(knownHostName(for: key, in: "# c\ngithub.com,140.82.121.4 ssh-ed25519 \(b64)\n"), "github.com")
    }

    func testBracketedPort() {
        XCTAssertEqual(knownHostName(for: key, in: "[git.example.com]:2222 ssh-ed25519 \(b64)"), "git.example.com:2222")
    }

    func testBracketedWithoutPort() {
        XCTAssertEqual(knownHostName(for: key, in: "[host.example] ssh-ed25519 \(b64)"), "host.example")
    }

    func testSkipsHashedAndWildcardAndMarkers() {
        let text = "|1|abc=|def= ssh-ed25519 \(b64)\n@cert-authority *.x ssh-ed25519 \(b64)\n*.corp ssh-ed25519 \(b64)\n"
        XCTAssertNil(knownHostName(for: key, in: text))
    }

    func testNoMatch() {
        XCTAssertNil(knownHostName(for: Data([1]), in: "h ssh-ed25519 \(b64)"))
    }

    func testTabsMultipleSpacesAndTrailingComment() {
        XCTAssertEqual(knownHostName(for: key, in: "  box.lan \t ssh-ed25519   \(b64)  my comment"), "box.lan")
    }

    func testSkipsWildcardNameButTakesNextName() {
        XCTAssertEqual(knownHostName(for: key, in: "*.corp,real.corp ssh-ed25519 \(b64)"), "real.corp")
    }
}
