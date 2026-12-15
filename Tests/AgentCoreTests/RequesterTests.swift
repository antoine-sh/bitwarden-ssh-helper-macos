import XCTest
@testable import AgentCore

final class RequesterTests: XCTestCase {
    func testTerminalChain() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh", "/usr/bin/git", "/bin/zsh",
            "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"])
        XCTAssertEqual(r, Requester(originatingApp: "Terminal", chain: ["Terminal", "zsh", "git", "ssh"]))
    }
    func testNestedHelperAppUsesOutermostApp() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh",
            "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)"])
        XCTAssertEqual(r, Requester(originatingApp: "Cursor", chain: ["Cursor", "ssh"]))
    }
    func testNoAppFallsBackToTopProcess() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh", "/usr/sbin/cron"])
        XCTAssertEqual(r, Requester(originatingApp: "cron", chain: ["cron", "ssh"]))
    }
    func testEmpty() { XCTAssertEqual(makeRequester(ancestorPathsLeafFirst: []).originatingApp, "unknown") }
    func testPeerIsAppItself() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/Applications/Foo Bar.app/Contents/MacOS/x"])
        XCTAssertEqual(r, Requester(originatingApp: "Foo Bar", chain: ["Foo Bar"]))
    }
}
