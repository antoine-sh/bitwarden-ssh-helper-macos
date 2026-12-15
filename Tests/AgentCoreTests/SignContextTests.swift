import XCTest
@testable import AgentCore

final class SignContextTests: XCTestCase {
    let blob = Data([9, 9])
    let requester = Requester(originatingApp: "Cursor", chain: ["Cursor", "ssh"])
    let describeHost: (Data) -> String = { $0 == Data([1]) ? "github.com" : "build.example.com" }
    let fingerprint: (Data) -> String = { _ in "SHA256:abc" }

    func bind(_ key: UInt8, forwarding: Bool) -> SessionBind {
        SessionBind(hostKey: Data([key]), sessionID: Data(), signature: Data(), isForwarding: forwarding)
    }

    func make(_ data: Data, _ state: ConnectionState, _ names: KeyNameStore = KeyNameStore()) -> SignContext {
        makeSignContext(keyBlob: blob, data: data, state: state, requester: requester,
                        keyNames: names, describeHost: describeHost, fingerprint: fingerprint)
    }

    func testHostTargetFromLastBind() {
        var state = ConnectionState()
        state.record(bind(1, forwarding: false))
        let names = KeyNameStore()
        names.update([Identity(keyBlob: blob, comment: "GitHub")])
        let c = make(Data("plain".utf8), state, names)
        XCTAssertEqual(c.target, .host("github.com"))
        XCTAssertNil(c.forwardedFrom)
        XCTAssertEqual(c.keyLabel, "GitHub")
    }

    func testGitSigningBeatsHost() {
        var state = ConnectionState()
        state.record(bind(1, forwarding: false))
        var w = SSHWriter(); w.writeString(Data("git".utf8))
        XCTAssertEqual(make(Data("SSHSIG".utf8) + w.data, state).target, .gitSigning)
    }

    func testOtherNamespaceIsSignature() {
        var w = SSHWriter(); w.writeString(Data("file".utf8))
        XCTAssertEqual(make(Data("SSHSIG".utf8) + w.data, ConnectionState()).target,
                       .signature(namespace: "file"))
    }

    func testNoBindIsUnknownHost() {
        XCTAssertEqual(make(Data("plain".utf8), ConnectionState()).target, .unknownHost)
    }

    func testUnknownKeyUsesFingerprint() {
        XCTAssertEqual(make(Data("plain".utf8), ConnectionState()).keyLabel, "SHA256:abc")
    }

    func testEmptyCommentCountsAsNoName() {
        let names = KeyNameStore()
        names.update([Identity(keyBlob: blob, comment: "")])
        XCTAssertNil(names.name(for: blob))
    }

    func testUpdateMergesIntoExistingNames() {
        let names = KeyNameStore()
        names.update([Identity(keyBlob: Data([1]), comment: "A")])
        names.update([Identity(keyBlob: Data([2]), comment: "B")])
        XCTAssertEqual(names.name(for: Data([1])), "A")
        XCTAssertEqual(names.name(for: Data([2])), "B")
    }

    func testForwarded() {
        var state = ConnectionState()
        state.record(bind(2, forwarding: true))
        state.record(bind(1, forwarding: false))
        XCTAssertTrue(state.isForwarded)
        XCTAssertEqual(state.originHostKey, Data([2]))
        XCTAssertEqual(state.destinationHostKey, Data([1]))
        let c = make(Data("plain".utf8), state)
        XCTAssertEqual(c.forwardedFrom, "build.example.com")
        XCTAssertEqual(c.target, .host("github.com"))
    }

    func testBindAfterAuthBindRefused() {
        var state = ConnectionState()
        XCTAssertTrue(state.record(bind(1, forwarding: false)))
        XCTAssertFalse(state.record(bind(2, forwarding: false)))
        XCTAssertEqual(state.destinationHostKey, Data([1]))
    }

    func testBindsCappedAt16() {
        var state = ConnectionState()
        for _ in 0..<16 { XCTAssertTrue(state.record(bind(2, forwarding: true))) }
        XCTAssertFalse(state.record(bind(1, forwarding: false)))
        XCTAssertEqual(state.destinationHostKey, Data([2]))
    }

    func testNamespaceSanitizedForDisplay() {
        let ns = "x\" data\napprove " + String(repeating: "a", count: 100)
        var w = SSHWriter(); w.writeString(Data(ns.utf8))
        guard case .signature(let shown) = make(Data("SSHSIG".utf8) + w.data, ConnectionState()).target
        else { return XCTFail("expected a signature target") }
        XCTAssertEqual(shown, "x??data?approve?" + String(repeating: "a", count: 32) + "…")
    }

    func testTargetLabels() {
        XCTAssertEqual(Target.host("h").label, "h")
        XCTAssertEqual(Target.unknownHost.label, "unknown host")
        XCTAssertEqual(Target.gitSigning.label, "git signing")
        XCTAssertEqual(Target.signature(namespace: "file").label, "file signing")
    }

    func testPromptReasons() {
        let r = requester
        func ctx(_ t: Target, _ f: String? = nil) -> SignContext {
            SignContext(keyBlob: Data(), keyLabel: "GitHub", target: t, requester: r, forwardedFrom: f)
        }
        XCTAssertEqual(promptReason(ctx(.host("github.com"))), "approve Cursor → ssh using 'GitHub' for github.com")
        XCTAssertEqual(promptReason(ctx(.unknownHost)), "approve Cursor → ssh using 'GitHub' for an unknown host")
        XCTAssertEqual(promptReason(ctx(.gitSigning)), "approve Cursor → ssh signing a git commit with 'GitHub'")
        XCTAssertEqual(promptReason(ctx(.signature(namespace: "file"))), "approve Cursor → ssh signing \"file\" data with 'GitHub'")
        XCTAssertEqual(promptReason(ctx(.host("github.com"), "build.example.com")),
                       "approve a forwarded request from build.example.com, which says it is for github.com, using 'GitHub'")
        XCTAssertEqual(promptReason(ctx(.unknownHost, "b")), "approve a forwarded request from b, which says it is for an unknown host, using 'GitHub'")
        XCTAssertEqual(promptReason(ctx(.gitSigning, "b")), "approve a forwarded request from b, which says it is for a git commit, using 'GitHub'")
        XCTAssertEqual(promptReason(ctx(.signature(namespace: "file"), "b")), "approve a forwarded request from b, which says it is for \"file\" data, using 'GitHub'")
    }
}
