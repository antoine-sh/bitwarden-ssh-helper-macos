import XCTest
@testable import AgentCore

final class SignContextTests: XCTestCase {
    let blob = Data([9, 9])
    let requester = Requester(originatingApp: "Cursor", chain: ["Cursor", "ssh"])
    let describeHost: (Data) -> String = {
        $0 == Data([1]) ? "github.com" : $0 == Data([2]) ? "build.example.com" : "key of \($0.count) bytes"
    }
    let fingerprint: (Data) -> String = { _ in "SHA256:abc" }

    func bind(_ key: UInt8, forwarding: Bool, session: UInt8 = 0) -> SessionBind {
        SessionBind(hostKey: Data([key]), sessionID: Data([session]), signature: Data(), isForwarding: forwarding)
    }

    /// A state that takes every bind's signature as valid, to test the rules around it.
    func unverified() -> ConnectionState { ConnectionState(verify: { _ in true }) }

    func make(_ data: Data, _ state: ConnectionState, _ names: KeyNameStore = KeyNameStore(),
              keyBlob: Data? = nil) -> SignContext? {
        makeSignContext(keyBlob: keyBlob ?? blob, data: data, state: state, requester: requester,
                        keyNames: names, describeHost: describeHost, fingerprint: fingerprint)
    }

    func userauth(session: Data, hostKey: Data?) -> Data {
        var w = SSHWriter()
        w.writeString(session)
        w.writeByte(50)
        w.writeString(Data("git".utf8))
        w.writeString(Data("ssh-connection".utf8))
        w.writeString(Data((hostKey == nil ? "publickey" : "publickey-hostbound-v00@openssh.com").utf8))
        w.writeBool(true)
        w.writeString(Data("ssh-ed25519".utf8))
        w.writeString(blob)
        if let hostKey { w.writeString(hostKey) }
        return w.data
    }

    func testHostTargetFromVerifiedBindAndMatchingUserauth() {
        var state = ConnectionState()
        XCTAssertTrue(state.record(sessionBind(Captured.ed25519Bind)))
        let names = KeyNameStore()
        names.update([Identity(keyBlob: Captured.userKey, comment: "GitHub")])
        let c = make(Captured.ed25519Userauth, state, names, keyBlob: Captured.userKey)
        XCTAssertEqual(c?.target, .host("key of 51 bytes"))
        XCTAssertNil(c?.forwardedFrom)
        XCTAssertEqual(c?.keyLabel, "GitHub")
    }

    func testDataThatIsNotUserauthGetsNoHost() {
        var state = unverified()
        state.record(bind(1, forwarding: false))
        XCTAssertEqual(make(Data("plain".utf8), state)?.target, .unknownHost)
    }

    func testUserauthForAnotherSessionRefused() {
        var state = ConnectionState()
        state.record(sessionBind(Captured.ed25519Bind))
        XCTAssertNil(make(Captured.ecdsa256Userauth, state, keyBlob: Captured.userKey))
    }

    func testUserauthNamingAnotherHostKeyRefused() {
        var state = unverified()
        state.record(bind(1, forwarding: false, session: 7))
        XCTAssertEqual(make(userauth(session: Data([7]), hostKey: Data([1])), state)?.target, .host("github.com"))
        XCTAssertEqual(make(userauth(session: Data([7]), hostKey: nil), state)?.target, .host("github.com"))
        XCTAssertNil(make(userauth(session: Data([7]), hostKey: Data([2])), state))
    }

    func testForgedBindRefusedButForwardingKept() {
        var state = ConnectionState()
        var forged = sessionBind(Captured.forwardingBind)
        forged.sessionID[forged.sessionID.startIndex] ^= 1
        XCTAssertFalse(state.record(forged))
        let c = make(Data("plain".utf8), state)
        XCTAssertEqual(c?.forwardedFrom, "an unknown host")
        XCTAssertEqual(c?.target, .unknownHost)
    }

    func testAfterAFailedBindNoHostIsShown() {
        var state = ConnectionState()
        XCTAssertFalse(state.record(bind(1, forwarding: false)))
        XCTAssertTrue(state.record(sessionBind(Captured.ed25519Bind)))
        XCTAssertEqual(make(Captured.ed25519Userauth, state, keyBlob: Captured.userKey)?.target, .unknownHost)
    }

    func testForwardedTwoHops() {
        var state = ConnectionState()
        XCTAssertTrue(state.record(sessionBind(Captured.forwardingBind)))
        XCTAssertTrue(state.record(sessionBind(Captured.onwardBind)))
        let c = make(Captured.onwardUserauth, state, keyBlob: Captured.userKey)
        XCTAssertEqual(c?.forwardedFrom, "key of 51 bytes")
        XCTAssertEqual(c?.target, .host("key of 104 bytes"))
        XCTAssertEqual(state.originHostKey, sessionBind(Captured.forwardingBind).hostKey)
    }

    func testForwardedWithoutOnwardBindGetsNoHost() {
        var state = ConnectionState()
        state.record(sessionBind(Captured.forwardingBind))
        let c = make(Captured.onwardUserauth, state, keyBlob: Captured.userKey)
        XCTAssertNotNil(c?.forwardedFrom)
        XCTAssertEqual(c?.target, .unknownHost)
    }

    func testRepeatedBindAcceptedOnceAndSessionCannotChangeKey() {
        var state = unverified()
        XCTAssertTrue(state.record(bind(1, forwarding: true, session: 1)))
        XCTAssertTrue(state.record(bind(1, forwarding: true, session: 1)))
        XCTAssertFalse(state.record(bind(2, forwarding: true, session: 1)))
    }

    func testGitSigningBeatsHost() {
        var state = unverified()
        state.record(bind(1, forwarding: false))
        var w = SSHWriter(); w.writeString(Data("git".utf8))
        XCTAssertEqual(make(Data("SSHSIG".utf8) + w.data, state)?.target, .gitSigning)
    }

    func testOtherNamespaceIsSignature() {
        var w = SSHWriter(); w.writeString(Data("file".utf8))
        XCTAssertEqual(make(Data("SSHSIG".utf8) + w.data, ConnectionState())?.target,
                       .signature(namespace: "file"))
    }

    func testNoBindIsUnknownHost() {
        XCTAssertEqual(make(Data("plain".utf8), ConnectionState())?.target, .unknownHost)
    }

    func testUnknownKeyUsesFingerprint() {
        XCTAssertEqual(make(Data("plain".utf8), ConnectionState())?.keyLabel, "SHA256:abc")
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
        var state = unverified()
        state.record(bind(2, forwarding: true, session: 1))
        state.record(bind(1, forwarding: false, session: 2))
        XCTAssertTrue(state.isForwarded)
        XCTAssertEqual(state.originHostKey, Data([2]))
        XCTAssertEqual(make(Data("plain".utf8), state)?.forwardedFrom, "build.example.com")
    }

    func testBindAfterAuthBindRefused() {
        var state = unverified()
        XCTAssertTrue(state.record(bind(1, forwarding: false, session: 1)))
        XCTAssertFalse(state.record(bind(2, forwarding: false, session: 2)))
    }

    func testBindsCappedAt16() {
        var state = unverified()
        for i in 0..<16 { XCTAssertTrue(state.record(bind(2, forwarding: true, session: UInt8(i)))) }
        XCTAssertFalse(state.record(bind(1, forwarding: false, session: 16)))
    }

    func testNamespaceSanitizedForDisplay() {
        let ns = "x\" data\napprove " + String(repeating: "a", count: 100)
        var w = SSHWriter(); w.writeString(Data(ns.utf8))
        guard case .signature(let shown)? = make(Data("SSHSIG".utf8) + w.data, ConnectionState())?.target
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
