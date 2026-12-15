# Bitwarden SSH Approval Proxy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A macOS menu-bar app that sits in front of Bitwarden's SSH agent socket and asks for Touch ID before each signature.

**Architecture:** A platform-neutral `AgentCore` library holds the SSH agent wire protocol, request parsing, approval memory, approval queue and the per-connection proxy loop. It talks only to abstract channels and an `Approver` protocol, so it is fully unit-tested. A thin `BitwardenSSHHelper` app target supplies the macOS parts: peer process lookup, `LAContext`, lock/sleep observers, `launchctl setenv` and the SwiftUI `MenuBarExtra`.

**Tech Stack:** Swift 5.9+, Swift Package Manager, XCTest, SwiftUI `MenuBarExtra`, LocalAuthentication, CryptoKit, ServiceManagement. No third-party dependencies.

**Spec:** `docs/design.md`

## Global Constraints

- Platform: macOS 14+ (`platforms: [.macOS(.v14)]`). Swift tools version 5.9.
- `AgentCore` imports only Foundation (plus `Glibc`/`Darwin` for sockets) and must build and test on Linux too. Every app source file is wrapped in `#if os(macOS)`, and the target has a `#else` stub `main.swift` that prints `BitwardenSSHHelper runs on macOS only` and exits 1.
- No third-party packages.
- Run tests with `swift test` on the Mac. This container has no Swift toolchain, so the executor runs them on macOS, or installs a Linux toolchain first.
- Agent protocol constants (draft-miller-ssh-agent): `FAILURE = 5`, `SUCCESS = 6`, `REQUEST_IDENTITIES = 11`, `IDENTITIES_ANSWER = 12`, `SIGN_REQUEST = 13`, `SIGN_RESPONSE = 14`, `EXTENSION = 27`. Max frame length: 262144 bytes (`256 * 1024`, same as OpenSSH).
- Companion directory: `~/.bw-ssh-helper` (mode 0700). Proxy socket: `~/.bw-ssh-helper/agent.sock` (mode 0600). Bitwarden socket: `~/.bw-ssh-helper/<32 lowercase hex chars>.sock`. The name is generated once and stored under the UserDefaults key `bitwardenSocketName`.
- Remember duration: UserDefaults key `rememberMinutes`. Allowed values 0, 1, 5, 15. Default 5. 0 means "always ask".
- Prompt timeout: 60 seconds, then deny. Request log capacity: 20, in memory only.
- Approval memory key: (key blob, target, originating app). Forwarded requests are never remembered and never served from memory.
- All approvals are forgotten on screen lock, on sleep and on "Forget all approvals".
- The companion never writes to `~/.ssh` or shell rc files.
- Bundle identifier: `local.bitwarden-ssh-helper`. `LSUIElement = true`. Ad-hoc signed.
- Commit after every task, on branch `claude/quirky-ptolemy-w52nxo`. The repository uses SHA-256 object format.

**Spec clarifications decided here:**
- `session-bind` carries the server's host **key**, not its name. The host label is the first matching non-hashed hostname in `~/.ssh/known_hosts`, else the key's `SHA256:` fingerprint.
- macOS shows the Touch ID reason as "*BitwardenSSHHelper is trying to* <reason>". The reason strings in Task 5 are therefore verb phrases starting with "approve".

## Review Focus

1. **A client disconnects while its prompt is showing** (Ctrl-C on `ssh`). Expected: no crash, and the session ends cleanly. → Task 7 test `testClientEOFWhilePromptPendingEndsSession`.
2. **Bitwarden is not running, or its socket is gone** (it restarted without the env var). Expected: every request gets `FAILURE` at once, ssh moves on, and the status turns "socket missing". → Task 7 test `testUpstreamUnavailableRepliesFailure`.
3. **Malformed or oversized frames from a client.** Expected: the connection closes with no crash and no forwarding. → Task 1 test `testOversizedFrameThrows`, Task 2 test `testTruncatedSignRequestThrows`.
4. **A request from an Electron helper app** (`/Applications/Cursor.app/Contents/Frameworks/Cursor Helper.app/...`). Expected: the originating app is `Cursor`, not `Cursor Helper`. → Task 4 test `testNestedHelperAppUsesOutermostApp`.
5. **The screen locks, or the remember time is set to Off, while requests are queued.** Expected: a queued request checks approval memory when its turn comes and prompts if that memory is gone. It never inherits the previous prompt's result. → Task 6 test `testQueuedRequestRechecksCacheAtItsTurn`.

---

## File Structure

```
Package.swift
Makefile                                  # make app → build/BitwardenSSHHelper.app
Resources/Info.plist
README.md
Sources/AgentCore/
  Wire.swift            # framing + SSHReader/SSHWriter
  Messages.swift        # AgentRequest, Identity, SessionBind, parsing, SSHSIG namespace
  KnownHosts.swift      # known_hosts lookup by host key blob
  Requester.swift       # originating app + chain from ancestor paths
  SignContext.swift     # Target, SignContext, ConnectionState, KeyNameStore, prompt reason
  ApprovalCache.swift   # timed memory
  ApprovalQueue.swift   # serialized prompts, timeout, Decision
  RequestLog.swift      # last 20 entries
  ProxySession.swift    # MessageChannel protocol + per-connection loop
  UnixSocket.swift      # listen/accept/connect + FDChannel
Sources/BitwardenSSHHelper/
  main.swift            # #if !os(macOS) stub; else BitwardenSSHHelperApp.main()
  App.swift             # @main-equivalent SwiftUI App, MenuBarExtra
  AppModel.swift        # wiring, server loop, status, settings
  Paths.swift           # directory, socket paths, launchctl setenv
  PeerProcess.swift     # LOCAL_PEERPID, ancestry paths
  TouchIDApprover.swift # LAContext Approver
  LockObserver.swift    # lock/sleep → forgetAll
  HostDescriber.swift   # known_hosts + CryptoKit fingerprint
  MenuView.swift
  SetupView.swift
Tests/AgentCoreTests/   # one file per core source file
```

---

### Task 1: Package scaffold and wire framing

**Files:**
- Create: `Package.swift`, `Sources/AgentCore/Wire.swift`, `Sources/BitwardenSSHHelper/main.swift` (Linux stub only for now), `.gitignore` (`.build/`, `build/`)
- Test: `Tests/AgentCoreTests/WireTests.swift`

**Interfaces:**
- Produces:
  - `public struct AgentFrame: Equatable { public var type: UInt8; public var payload: Data }`
  - `public enum AgentMessageType { public static let failure: UInt8 = 5, success = 6, requestIdentities = 11, identitiesAnswer = 12, signRequest = 13, signResponse = 14, extension_ = 27 }`
  - `public enum WireError: Error, Equatable { case frameTooLarge(Int), truncated, emptyFrame }`
  - `public enum Wire { static let maxFrameLength = 262_144; static func encode(_: AgentFrame) -> Data; static func decode(from buffer: inout Data) throws -> AgentFrame? }`. It returns `nil` while the buffer is incomplete, and removes the consumed bytes on success.
  - `public struct SSHReader { init(_ data: Data); mutating func readByte() throws -> UInt8; readUInt32() throws -> UInt32; readString() throws -> Data; readBool() throws -> Bool; var isAtEnd: Bool }`. Every read past the end throws `WireError.truncated`.
  - `public struct SSHWriter { init(); mutating func writeByte(_:), writeUInt32(_:), writeString(_: Data), writeBool(_:); var data: Data }`
  - `extension AgentFrame { public static let failure = AgentFrame(type: 5, payload: Data()) }`

- [ ] **Step 1: Write the failing tests**

```swift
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
    XCTAssertEqual(buf.count, 6)            // nothing consumed
}
func testOversizedFrameThrows() {
    var buf = Data([0, 0x04, 0, 1])         // 262145
    XCTAssertThrowsError(try Wire.decode(from: &buf)) { XCTAssertEqual($0 as? WireError, .frameTooLarge(262_145)) }
}
func testZeroLengthFrameThrows() {
    var buf = Data([0, 0, 0, 0])
    XCTAssertThrowsError(try Wire.decode(from: &buf)) { XCTAssertEqual($0 as? WireError, .emptyFrame) }
}
func testReaderWriterRoundTrip() throws {
    var w = SSHWriter(); w.writeString(Data("ab".utf8)); w.writeUInt32(7); w.writeBool(true)
    var r = SSHReader(w.data)
    XCTAssertEqual(try r.readString(), Data("ab".utf8))
    XCTAssertEqual(try r.readUInt32(), 7)
    XCTAssertEqual(try r.readBool(), true)
    XCTAssertTrue(r.isAtEnd)
    XCTAssertThrowsError(try r.readByte())
}
```

- [ ] **Step 2: Run `swift test --filter WireTests`.** Expected: a build failure (types not defined).
- [ ] **Step 3: Write `Package.swift`** (library `AgentCore`, executable `BitwardenSSHHelper` depending on it, test target `AgentCoreTests`, macOS 14) **and implement `Wire.swift`** to the interfaces above. Lengths are big-endian.
- [ ] **Step 4: Run `swift test --filter WireTests`.** Expected: all pass.
- [ ] **Step 5: Commit:** `git add -A && git commit -m "Add package scaffold and agent wire framing"`

---

### Task 2: Agent message parsing

**Files:**
- Create: `Sources/AgentCore/Messages.swift`
- Test: `Tests/AgentCoreTests/MessagesTests.swift`

**Interfaces:**
- Consumes: `AgentFrame`, `SSHReader`, `SSHWriter`, `WireError` (Task 1)
- Produces:
  - `public struct Identity: Equatable { public var keyBlob: Data; public var comment: String }`
  - `public struct SessionBind: Equatable { public var hostKey: Data; public var sessionID: Data; public var signature: Data; public var isForwarding: Bool }`
  - `public enum AgentRequest: Equatable { case requestIdentities; case sign(keyBlob: Data, data: Data, flags: UInt32); case sessionBind(SessionBind); case other(type: UInt8) }`
  - `public func parseRequest(_: AgentFrame) throws -> AgentRequest`. An extension other than `session-bind@openssh.com` gives `.other(type: 27)`.
  - `public func parseIdentitiesAnswer(_: AgentFrame) throws -> [Identity]`. It throws `WireError.truncated` if the frame type is not 12.
  - `public func sshsigNamespace(_ data: Data) -> String?`. It returns the namespace when `data` starts with the 6 bytes `SSHSIG` followed by an SSH string, else `nil`.

- [ ] **Step 1: Write the failing tests.** Build frames with `SSHWriter` in a test helper.

```swift
func testParseSign() throws {
    var w = SSHWriter(); w.writeString(Data([0xAA])); w.writeString(Data("hello".utf8)); w.writeUInt32(2)
    XCTAssertEqual(try parseRequest(AgentFrame(type: 13, payload: w.data)),
                   .sign(keyBlob: Data([0xAA]), data: Data("hello".utf8), flags: 2))
}
func testTruncatedSignRequestThrows() {
    var w = SSHWriter(); w.writeString(Data([0xAA]))
    XCTAssertThrowsError(try parseRequest(AgentFrame(type: 13, payload: w.data)))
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
func testSSHSIGNamespace() {
    var w = SSHWriter(); w.writeString(Data("git".utf8))
    XCTAssertEqual(sshsigNamespace(Data("SSHSIG".utf8) + w.data), "git")
    XCTAssertNil(sshsigNamespace(Data("userauth-bytes".utf8)))
}
```

- [ ] **Step 2: Run `swift test --filter MessagesTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `Messages.swift`** to the interfaces.
- [ ] **Step 4: Run `swift test --filter MessagesTests`.** Expected: all pass.
- [ ] **Step 5: Commit:** `git commit -am "Parse agent requests, identities and SSHSIG namespace"` (stage the new files first).

---

### Task 3: known_hosts lookup

**Files:**
- Create: `Sources/AgentCore/KnownHosts.swift`
- Test: `Tests/AgentCoreTests/KnownHostsTests.swift`

**Interfaces:**
- Produces: `public func knownHostName(for hostKey: Data, in knownHosts: String) -> String?`
  - Skip blank lines, `#` comments, lines starting with `@` (cert-authority / revoked) and hashed entries (`|1|…`).
  - A line matches when its third field, base64-decoded, equals `hostKey`.
  - The result is the first hostname of the first matching line that has no `*` or `?`. `[host]:port` becomes `host:port`.

- [ ] **Step 1: Write the failing tests**

```swift
let key = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8)
lazy var b64 = key.base64EncodedString()
func testFindsPlainHost() {
    XCTAssertEqual(knownHostName(for: key, in: "# c\ngithub.com,140.82.121.4 ssh-ed25519 \(b64)\n"), "github.com")
}
func testBracketedPort() {
    XCTAssertEqual(knownHostName(for: key, in: "[git.example.com]:2222 ssh-ed25519 \(b64)"), "git.example.com:2222")
}
func testSkipsHashedAndWildcardAndMarkers() {
    let text = "|1|abc=|def= ssh-ed25519 \(b64)\n@cert-authority *.x ssh-ed25519 \(b64)\n*.corp ssh-ed25519 \(b64)\n"
    XCTAssertNil(knownHostName(for: key, in: text))
}
func testNoMatch() { XCTAssertNil(knownHostName(for: Data([1]), in: "h ssh-ed25519 \(b64)")) }
```

- [ ] **Step 2: Run `swift test --filter KnownHostsTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `knownHostName`.**
- [ ] **Step 4: Run `swift test --filter KnownHostsTests`.** Expected: pass.
- [ ] **Step 5: Commit:** `"Resolve host names from known_hosts by host key"`

---

### Task 4: Requester identity (originating app)

**Files:**
- Create: `Sources/AgentCore/Requester.swift`
- Test: `Tests/AgentCoreTests/RequesterTests.swift`

**Interfaces:**
- Produces:
  - `public struct Requester: Equatable, Sendable { public var originatingApp: String; public var chain: [String] }`. `chain` is root-first and starts with `originatingApp`, e.g. `["Terminal", "zsh", "git", "ssh"]`.
  - `public func makeRequester(ancestorPathsLeafFirst paths: [String]) -> Requester`. `paths[0]` is the socket peer, and the last entry is the process just below launchd.
  - The originating app is the nearest ancestor whose path contains `.app/`. Its name is the **first** `X.app` component in that path, without `.app`. If no ancestor has one, it is the basename of the last path.
  - `chain` = `[originatingApp]` + basenames of the processes strictly below that ancestor, root-first. An empty `paths` gives `Requester(originatingApp: "unknown", chain: ["unknown"])`.

- [ ] **Step 1: Write the failing tests**

```swift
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
```

- [ ] **Step 2: Run `swift test --filter RequesterTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `makeRequester`.**
- [ ] **Step 4: Run `swift test --filter RequesterTests`.** Expected: pass.
- [ ] **Step 5: Commit:** `"Derive originating app and process chain"`

---

### Task 5: Sign context, connection state and prompt text

**Files:**
- Create: `Sources/AgentCore/SignContext.swift`
- Test: `Tests/AgentCoreTests/SignContextTests.swift`

**Interfaces:**
- Consumes: `SessionBind`, `Identity`, `sshsigNamespace` (Task 2), `Requester` (Task 4)
- Produces:
  - `public enum Target: Hashable, Sendable { case host(String); case unknownHost; case gitSigning; case signature(namespace: String) }`
  - `public struct ConnectionState { public init(); public mutating func record(_: SessionBind); public var isForwarded: Bool; public var originHostKey: Data?; public var destinationHostKey: Data? }`
    - `isForwarded`: some recorded bind has `isForwarding`.
    - `originHostKey`: the first bind with `isForwarding`.
    - `destinationHostKey`: the last bind.
  - `public final class KeyNameStore: @unchecked Sendable { public init(); public func update(_: [Identity]); public func name(for keyBlob: Data) -> String? }`. It is lock-protected, and an empty comment counts as no name.
  - `public struct SignContext: Equatable, Sendable { public var keyBlob: Data; public var keyLabel: String; public var target: Target; public var requester: Requester; public var forwardedFrom: String? }`
  - `public func makeSignContext(keyBlob: Data, data: Data, state: ConnectionState, requester: Requester, keyNames: KeyNameStore, describeHost: (Data) -> String, fingerprint: (Data) -> String) -> SignContext`
    - Target: SSHSIG namespace `git` → `.gitSigning`. Another namespace → `.signature(namespace:)`. Otherwise `destinationHostKey` present → `.host(describeHost(key))`. Otherwise `.unknownHost`.
    - `keyLabel` is the key name, else `fingerprint(keyBlob)`.
    - `forwardedFrom` is `describeHost(originHostKey)` when `isForwarded`.
  - `public func promptReason(_: SignContext) -> String`. The exact copy, where `<chain>` = `requester.chain.joined(separator: " → ")`:
    - `.host(h)`: `approve <chain> using '<key>' for <h>`
    - `.unknownHost`: `approve <chain> using '<key>' for an unknown host`
    - `.gitSigning`: `approve <chain> signing a git commit with '<key>'`
    - `.signature(ns)`: `approve <chain> signing "<ns>" data with '<key>'`
    - forwarded, any target: `approve a forwarded request from <origin> to <target text> using '<key>'`. `<target text>` is `h`, `an unknown host`, `a git commit` or `"<ns>" data`.
  - `extension Target { public var label: String }`: `h`, `unknown host`, `git signing`, `ns signing`. Used by the request log.

- [ ] **Step 1: Write the failing tests.** Use stubs `describeHost = { $0 == Data([1]) ? "github.com" : "build.example.com" }` and `fingerprint = { _ in "SHA256:abc" }`.

```swift
func testHostTargetFromLastBind() { /* record bind(hostKey [1], fwd false); sign non-SSHSIG
    → target .host("github.com"), forwardedFrom nil, keyLabel "GitHub" after keyNames.update([Identity(blob, "GitHub")]) */ }
func testGitSigningBeatsHost() { /* data = "SSHSIG"+string("git") → .gitSigning */ }
func testNoBindIsUnknownHost() { /* → .unknownHost */ }
func testUnknownKeyUsesFingerprint() { /* keyNames empty → keyLabel "SHA256:abc" */ }
func testForwarded() { /* binds: ([2], fwd true) then ([1], fwd false) → isForwarded, forwardedFrom "build.example.com", target .host("github.com") */ }
func testPromptReasons() {
    let r = Requester(originatingApp: "Cursor", chain: ["Cursor", "ssh"])
    func ctx(_ t: Target, _ f: String? = nil) -> SignContext { SignContext(keyBlob: Data(), keyLabel: "GitHub", target: t, requester: r, forwardedFrom: f) }
    XCTAssertEqual(promptReason(ctx(.host("github.com"))), "approve Cursor → ssh using 'GitHub' for github.com")
    XCTAssertEqual(promptReason(ctx(.unknownHost)), "approve Cursor → ssh using 'GitHub' for an unknown host")
    XCTAssertEqual(promptReason(ctx(.gitSigning)), "approve Cursor → ssh signing a git commit with 'GitHub'")
    XCTAssertEqual(promptReason(ctx(.signature(namespace: "file"))), "approve Cursor → ssh signing \"file\" data with 'GitHub'")
    XCTAssertEqual(promptReason(ctx(.host("github.com"), "build.example.com")),
                   "approve a forwarded request from build.example.com to github.com using 'GitHub'")
}
```

Write each commented test out in full with `XCTAssertEqual` on the listed values.

- [ ] **Step 2: Run `swift test --filter SignContextTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `SignContext.swift`.**
- [ ] **Step 4: Run `swift test --filter SignContextTests`.** Expected: pass.
- [ ] **Step 5: Commit:** `"Build sign context and Touch ID prompt text"`

---

### Task 6: Approval memory, queue and request log

**Files:**
- Create: `Sources/AgentCore/ApprovalCache.swift`, `Sources/AgentCore/ApprovalQueue.swift`, `Sources/AgentCore/RequestLog.swift`
- Test: `Tests/AgentCoreTests/ApprovalTests.swift`

**Interfaces:**
- Consumes: `SignContext`, `Target`, `promptReason` (Task 5)
- Produces:
  - `public struct ApprovalKey: Hashable, Sendable { public var keyBlob: Data; public var target: Target; public var originatingApp: String; public init(_ c: SignContext) }`
  - `public final class ApprovalCache: @unchecked Sendable { public init(duration: TimeInterval, now: @escaping @Sendable () -> Date = Date.init); public var duration: TimeInterval; public func isApproved(_: ApprovalKey) -> Bool; public func remember(_: ApprovalKey); public func forgetAll() }`. It is lock-protected. `remember` does nothing when `duration == 0`. An entry expires at `rememberTime + duration`, using the duration in force when it was remembered.
  - `public protocol Approver: Sendable { func approve(_ context: SignContext, reason: String) async -> Bool }`. Implementations must return `false` promptly when their task is cancelled.
  - `public enum Decision: Equatable, Sendable { case approved, remembered, denied }`
  - `public actor ApprovalQueue { public init(cache: ApprovalCache, approver: Approver, timeout: Duration = .seconds(60)); public func decide(_: SignContext) async -> Decision; public var pendingCount: Int }`
  - `public struct LogEntry: Equatable, Sendable { public var date: Date; public var app: String; public var key: String; public var target: String; public var decision: Decision }`
  - `public final class RequestLog: @unchecked Sendable { public init(capacity: Int = 20); public func append(_: LogEntry); public var entries: [LogEntry] }`. Entries are newest first and trimmed to the capacity.

**`decide` algorithm** (the tests do not fully pin it):
1. Not forwarded, and `cache.isApproved` → return `.remembered` without waiting.
2. Otherwise wait for the turn: chain onto a stored `tail: Task<Void, Never>?`, so prompts run strictly one at a time in arrival order. `pendingCount` counts the calls waiting or prompting.
3. When the turn comes, re-check step 1 (an approval granted while waiting covers it).
4. Run `approver.approve(ctx, reason: promptReason(ctx))` in a task group alongside `Task.sleep(for: timeout)`. The first to finish wins and the other is cancelled. A timeout means `false`.
5. Approved and not forwarded → `cache.remember`. Return `.approved` or `.denied`.

- [ ] **Step 1: Write the failing tests.** Use a `StubApprover` actor that records calls and returns scripted answers, optionally after a delay, and a mutable clock.

```swift
func testCacheExpiry() { /* duration 300; remember; now += 299 → approved; now += 2 → not approved */ }
func testZeroDurationNeverRemembers() { /* duration 0; remember → isApproved false */ }
func testApprovedThenRemembered() async { /* approver true → .approved; same ctx again → .remembered, approver called once */ }
func testDifferentAppPromptsAgain() async { /* same key+target, originatingApp "Terminal" vs "Cursor" → two prompts */ }
func testForwardedNeverRemembered() async { /* forwardedFrom set; approve twice → both .approved, approver called twice */ }
func testDeniedNotRemembered() async { /* approver false → .denied; again → prompts again */ }
func testTimeoutDenies() async { /* approver never returns until cancelled; timeout .milliseconds(50) → .denied */ }
func testConcurrentRequestsShareOnePrompt() async { /* approver true after 50 ms; two identical decide calls concurrently
    → one .approved, one .remembered, approver called once */ }
func testQueuedRequestRechecksCacheAtItsTurn() async { /* cache duration 0; approver true after 50 ms;
    two identical decide calls concurrently → both .approved, approver called twice
    (a queued request must consult the cache at its turn, never inherit the previous prompt's result) */ }
func testRequestLogCapacity() { /* append 25 → 20 entries, newest first */ }
```

- [ ] **Step 2: Run `swift test --filter ApprovalTests`.** Expected: a build failure.
- [ ] **Step 3: Implement the three files.**
- [ ] **Step 4: Run `swift test --filter ApprovalTests`.** Expected: all pass, with no test taking longer than 1 second.
- [ ] **Step 5: Commit:** `"Add approval memory, serialized approval queue and request log"`

---

### Task 7: Proxy session loop

**Files:**
- Create: `Sources/AgentCore/ProxySession.swift`
- Test: `Tests/AgentCoreTests/ProxySessionTests.swift`

**Interfaces:**
- Consumes: everything from Tasks 1–6
- Produces:
  - `public protocol MessageChannel: Sendable { func receive() async throws -> AgentFrame?; func send(_: AgentFrame) async throws; func close() }`. `receive` returns `nil` at EOF.
  - `public struct ProxyEnvironment: Sendable` with:
    - `queue: ApprovalQueue`
    - `keyNames: KeyNameStore`
    - `describeHost: @Sendable (Data) -> String`
    - `fingerprint: @Sendable (Data) -> String`
    - `openUpstream: @Sendable () async throws -> MessageChannel`
    - `onDecision: @Sendable (SignContext, Decision) -> Void`
    - `onUpstream: @Sendable (_ available: Bool) -> Void`
  - `public func runProxySession(client: MessageChannel, requester: Requester, env: ProxyEnvironment) async`

**Per-frame behaviour.** The upstream is opened lazily on the first frame that needs it and kept for the session. If it fails to open or a send/receive on it fails, reply `.failure`, call `onUpstream(false)` and drop it, so the next frame retries. A successful open calls `onUpstream(true)`.

| Request | Action |
|---|---|
| parse error | reply `.failure` |
| `.requestIdentities` | forward, relay reply; if it parses as identities, `keyNames.update` |
| `.sessionBind(b)` | `state.record(b)`, forward, relay reply |
| `.sign` | `makeSignContext`; `queue.decide`; `onDecision`; `.denied` → reply `.failure`, else forward and relay |
| `.other` | reply `.failure` |

Client EOF or a client error ends the loop. Both channels are closed on exit.

- [ ] **Step 1: Write the failing tests** with an in-memory `PipeChannel` pair (an `AsyncStream`-backed test helper), a fake upstream that answers type 11 with a scripted identities answer and type 13 with `AgentFrame(type: 14, payload: …)`, and `StubApprover` from Task 6, moved to `Tests/AgentCoreTests/Support.swift`.

```swift
func testListIsForwardedWithoutPrompt() async { /* send type 11 → receive type 12; approver call count 0 */ }
func testApprovedSignIsForwarded() async { /* approver true → client receives type 14; onDecision got .approved */ }
func testDeniedSignNeverReachesUpstream() async { /* approver false → client receives type 5; upstream saw no type 13 */ }
func testAddIdentityRefused() async { /* type 17 → type 5; upstream saw nothing */ }
func testMalformedFrameRefused() async { /* type 13 with empty payload → type 5 */ }
func testUpstreamUnavailableRepliesFailure() async { /* openUpstream throws → type 5 promptly; onUpstream(false) called */ }
func testClientEOFWhilePromptPendingEndsSession() async { /* approver slow; send type 13 then finish client stream;
    runProxySession returns within timeout + 100 ms; no crash */ }
func testKeyNameFromListUsedInPrompt() async { /* list returns comment "GitHub"; then sign → approver reason contains "'GitHub'" */ }
```

- [ ] **Step 2: Run `swift test --filter ProxySessionTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `runProxySession`.**
- [ ] **Step 4: Run `swift test`** (the full suite). Expected: all pass.
- [ ] **Step 5: Commit:** `"Add per-connection proxy loop"`

---

### Task 8: Unix socket server and file-descriptor channel

**Files:**
- Create: `Sources/AgentCore/UnixSocket.swift`
- Test: `Tests/AgentCoreTests/UnixSocketTests.swift`

**Interfaces:**
- Consumes: `Wire`, `MessageChannel` (Tasks 1, 7)
- Produces:
  - `public enum UnixSocket`, with methods that throw `POSIXError` / `UnixSocketError.pathTooLong`:
    - `listen(path: String) throws -> Int32`: unlinks a stale file, binds, `chmod 0600`, backlog 16
    - `accept(_ fd: Int32) throws -> Int32`: blocking
    - `connect(path: String) throws -> Int32`
  - `public final class FDChannel: MessageChannel { public init(fd: Int32) }`. Blocking `read`/`write` run on a private serial `DispatchQueue` and are bridged with `withCheckedThrowingContinuation`. Bytes are buffered until `Wire.decode` yields a frame. Read returning 0 → `nil`. A `WireError` is rethrown. `close()` is idempotent.
  - `public let maxSocketPathLength = 103`

- [ ] **Step 1: Write the failing tests** using a temp directory under `FileManager.default.temporaryDirectory`.

```swift
func testListenConnectRoundTrip() async throws { /* listen; connect on another thread; accept; FDChannel both ends;
    send AgentFrame(type: 11) → other end receives it; close client → server receive returns nil */ }
func testListenReplacesStaleSocketAndSetsMode() throws { /* create file at path; listen succeeds; mode == 0o600 */ }
func testPathTooLong() { /* 120-char path → throws .pathTooLong */ }
func testFrameSplitAcrossWrites() async throws { /* write 3 bytes, then the rest via raw write(2) → one frame received */ }
```

- [ ] **Step 2: Run `swift test --filter UnixSocketTests`.** Expected: a build failure.
- [ ] **Step 3: Implement `UnixSocket.swift`.** Use `#if canImport(Darwin)` for `sockaddr_un` / `SOCK_STREAM` differences.
- [ ] **Step 4: Run `swift test`.** Expected: all pass.
- [ ] **Step 5: Commit:** `"Add Unix socket listener and frame channel"`

---

### Task 9: macOS platform glue

**Files:**
- Create: `Sources/BitwardenSSHHelper/Paths.swift`, `PeerProcess.swift`, `TouchIDApprover.swift`, `LockObserver.swift`, `HostDescriber.swift`

All are `#if os(macOS)`. There are no unit tests: these are thin system wrappers. Verification is manual, in Task 10.

**Interfaces:**
- Consumes: `Approver`, `SignContext`, `knownHostName`, `ApprovalCache`, `makeRequester`, `Requester`
- Produces:
  - `enum Paths`:
    - `static let directory: URL`: `~/.bw-ssh-helper`, created with 0700
    - `static let proxySocket: URL`: `directory/agent.sock`
    - `static func bitwardenSocket(defaults: UserDefaults = .standard) -> URL`: generates and stores `bitwardenSocketName` on first call, using 16 random bytes in hex
    - `static func exportEnvironment()`: runs `/bin/launchctl setenv SSH_AUTH_SOCK <proxy>` and `/bin/launchctl setenv BITWARDEN_SSH_AUTH_SOCK <bitwarden>` with `Process`
  - `func peerRequester(fd: Int32) -> Requester`:
    - gets the peer PID with `getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID)`
    - walks parents with `sysctl([CTL_KERN, KERN_PROC, KERN_PROC_PID, pid])` → `kp_eproc.e_ppid` until the PID is ≤ 1, at most 32 steps
    - gets each path with `proc_pidpath`
    - passes the paths, leaf-first, to `makeRequester`
  - `struct TouchIDApprover: Approver`:
    - takes `onPending: @Sendable (Bool) -> Void`
    - creates a new `LAContext` per call and calls `evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)`
    - wraps the call in `withTaskCancellationHandler`, with `context.invalidate()` on cancel
    - returns `false` on any error
  - `final class LockObserver`: `init(onLock: @escaping () -> Void)`, observing:
    - `NSWorkspace.shared.notificationCenter`: `.screensDidSleepNotification`, `.willSleepNotification`, `.sessionDidResignActiveNotification`
    - `DistributedNotificationCenter.default()`: `"com.apple.screenIsLocked"`
  - `enum HostDescriber`:
    - `static func describe(_ hostKey: Data) -> String`: reads `~/.ssh/known_hosts` (an unreadable file counts as empty), then `knownHostName`, else `fingerprint(hostKey)`
    - `static func fingerprint(_ blob: Data) -> String`: `"SHA256:" + base64(SHA256(blob))` with trailing `=` removed (CryptoKit), the same format as `ssh-keygen -l`

- [ ] **Step 1: Implement the five files** to the interfaces.
- [ ] **Step 2: Run `swift build`** on macOS. Expected: builds with no warnings in these files.
- [ ] **Step 3: Commit:** `"Add macOS peer lookup, Touch ID approver, lock observer and paths"`

---

### Task 10: App, menu and wiring

**Files:**
- Create: `Sources/BitwardenSSHHelper/App.swift`, `AppModel.swift`, `MenuView.swift`, `SetupView.swift`
- Modify: `Sources/BitwardenSSHHelper/main.swift` (macOS branch calls `BitwardenSSHHelperApp.main()`)

**Interfaces:**
- Consumes: all core types, plus Task 9.
- Produces: `@MainActor final class AppModel: ObservableObject`, with:
  - published state: `status: Status`, `log: [LogEntry]`, `rememberMinutes: Int`, `launchAtLogin: Bool`
  - `enum Status { case ok, socketMissing, promptPending }`, where `promptPending` takes precedence over `socketMissing`

**Behaviour:**
- **On init:**
  - `Paths.exportEnvironment()`
  - build the `ApprovalCache` from `rememberMinutes * 60`, the `ApprovalQueue`, a `LockObserver` calling `cache.forgetAll()`, and the `ProxyEnvironment`, with `openUpstream` = `FDChannel(fd: UnixSocket.connect(path: Paths.bitwardenSocket().path))`
  - start the accept loop on a detached thread. For each accepted fd: `peerRequester(fd:)`, then `Task { await runProxySession(...) }`
- **Status:**
  - `onUpstream` sets `socketMissing` / `ok`
  - a 10-second timer also sets `socketMissing` when the Bitwarden socket file is missing
- **Menu bar icon** (SF Symbols):
  - `key.fill` when ok
  - `key.slash` when the socket is missing
  - `key.radiowaves.forward.fill` when a prompt is pending
- **Menu contents, in order:**
  - the status line: "Ready", "Bitwarden socket not found — restart Bitwarden", or "Waiting for approval…"
  - the last 20 log entries, formatted `HH:mm  <app>  <key> → <target label>  <✓ approved | ✓ remembered | ✗ denied>`
  - "Forget all approvals"
  - a "Remember approvals" submenu: Off, 1 min, 5 min, 15 min. A change updates `cache.duration` and calls `forgetAll()`.
  - "Setup instructions…", which opens a window with `SetupView`
  - a "Launch at login" toggle (`SMAppService.mainApp.register()` / `unregister()`)
  - "Quit"
- **`SetupView` copy**, each block with a "Copy" button:
  1. `Host *\n    IdentityAgent ~/.bw-ssh-helper/agent.sock` — "Add to ~/.ssh/config"
  2. `export SSH_AUTH_SOCK=~/.bw-ssh-helper/agent.sock` — "Add to your shell profile (GUI apps get it automatically)"
  3. Text only: "In Bitwarden → Settings, set 'Ask for authorization when using SSH agent' to Never, enable Unlock with Touch ID, then quit and reopen Bitwarden once."

- [ ] **Step 1: Implement the four files.**
- [ ] **Step 2: Run `swift build`.** Expected: success.
- [ ] **Step 3: Commit:** `"Add menu bar app and wiring"`

---

### Task 11: Bundle, README and end-to-end check

**Files:**
- Create: `Makefile`, `Resources/Info.plist`, `README.md`

**Interfaces:**
- `make app`:
  - `swift build -c release`
  - assembles `build/BitwardenSSHHelper.app/Contents/{MacOS/BitwardenSSHHelper,Info.plist}`
  - runs `codesign --force --options runtime --sign - build/BitwardenSSHHelper.app`
- `make install`: copies the app to `/Applications`.
- `Info.plist`:
  - `CFBundleIdentifier` `local.bitwarden-ssh-helper`
  - `CFBundleExecutable` `BitwardenSSHHelper`
  - `LSUIElement` true
  - `LSMinimumSystemVersion` 14.0
- `README.md`:
  - what the app does
  - setup (same text as `SetupView`)
  - build steps
  - a **"Security model"** section, verbatim: *"This app is a convenience and a guardrail, not a security boundary. Any process running as your user can connect to Bitwarden's socket directly and sign without asking while the vault is unlocked. It does protect against abuse of a forwarded agent and makes every signature visible."*

- [ ] **Step 1: Write the three files.**
- [ ] **Step 2: Run `make app && codesign -dv build/BitwardenSSHHelper.app`.** Expected: `Signature=adhoc`.
- [ ] **Step 3: Manual end-to-end on the Mac.** For each, the expected result is in the arrow:
  - Install, launch, set Bitwarden to Never, restart Bitwarden.
  - `ssh-add -L` → lists the Bitwarden keys, with no prompt.
  - `ssh -T git@github.com` → Touch ID sheet "approve Terminal → ssh using '…' for github.com". Approve → success. Run again within 5 min → no prompt, and the log shows "remembered".
  - Lock the screen, unlock, run again → prompt.
  - Cancel the prompt → ssh fails with a permission or agent error, and the log shows "denied".
  - Make a signed git commit (`git commit -S`) → "signing a git commit".
  - Quit Bitwarden, then `ssh-add -L` → fails at once, and the icon shows `key.slash`.
  - Quit the companion, then `ssh -T git@github.com` → no agent, and ssh does not use Bitwarden directly.
- [ ] **Step 4: Commit:** `"Add app bundling, README and security model"`
