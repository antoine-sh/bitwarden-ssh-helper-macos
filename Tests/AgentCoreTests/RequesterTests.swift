import XCTest
@testable import AgentCore

final class RequesterTests: XCTestCase {
    func testTerminalChain() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh", "/usr/bin/git", "/bin/zsh",
            "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"])
        XCTAssertEqual(r, Requester(originatingApp: "Terminal", chain: ["Terminal", "git", "ssh"]))
    }
    func testXcodeGitDoesNotCountAsAppAndLoginIsHidden() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/bin/zsh", "/usr/bin/login",
            "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"])
        XCTAssertEqual(r, Requester(originatingApp: "Terminal", chain: ["Terminal", "git", "ssh"]))
    }
    func testOnlyShellsKeepsLeaf() {
        let r = makeRequester(ancestorPathsLeafFirst: ["/bin/zsh",
            "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"])
        XCTAssertEqual(r, Requester(originatingApp: "Terminal", chain: ["Terminal", "zsh"]))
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

    func testFetchCommand() {
        XCTAssertTrue(isGitFetch(arguments: ["ssh", "git@github.com", "git-upload-pack 'o/r.git'"]))
        XCTAssertTrue(isGitFetch(arguments: ["/usr/bin/ssh", "git@github.com", "git-upload-pack 'o/r.git'"]))
        XCTAssertTrue(isGitFetch(arguments: ["ssh", "-o", "SendEnv=GIT_PROTOCOL", "git@github.com",
                                             "git-upload-pack 'o/r.git'"]))
    }
    func testNotFetch() {
        XCTAssertFalse(isGitFetch(arguments: ["ssh", "git@github.com", "git-receive-pack 'o/r.git'"]))
        XCTAssertFalse(isGitFetch(arguments: ["ssh", "git@github.com", "git-upload-archive 'o/r.git'"]))
        XCTAssertFalse(isGitFetch(arguments: ["ssh", "host"]))
        XCTAssertFalse(isGitFetch(arguments: []))
        XCTAssertFalse(isGitFetch(arguments: ["ssh"]))
        XCTAssertFalse(isGitFetch(arguments: ["/usr/bin/sftp", "host", "git-upload-pack 'o/r.git'"]))
        XCTAssertFalse(isGitFetch(arguments: ["ssh", "git-upload-pack 'o/r.git'", "host"]))
    }
    func testMakeRequesterSetsFetch() {
        let paths = ["/usr/bin/ssh", "/usr/bin/git", "/usr/local/bin/herdr"]
        let fetch = makeRequester(ancestorPathsLeafFirst: paths,
                                  peerArguments: ["ssh", "git@github.com", "git-upload-pack 'o/r.git'"])
        XCTAssertTrue(fetch.isGitFetch)
        XCTAssertFalse(makeRequester(ancestorPathsLeafFirst: paths).isGitFetch)
    }
}
