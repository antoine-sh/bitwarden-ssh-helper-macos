# Git fetches without Touch ID — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** sign `git fetch` requests without a Touch ID prompt, keep prompting for everything else.

**Architecture:** the core decides whether the peer's command line is a fetch (`isGitFetch`) and stores it on `Requester`; `ApprovalQueue` answers `.fetch` before its cache when the request also has a host, is not forwarded and the setting allows it. The app reads the peer's argv with `KERN_PROCARGS2` and adds a menu toggle.

**Tech Stack:** Swift 5.9 package, XCTest; macOS app code (`#if os(macOS)`) is not compiled on Linux.

**Spec:** `docs/superpowers/specs/2026-12-15-git-fetch-auto-approve-design.md`

## Global Constraints

- Fetch = peer executable basename `ssh` AND last argument starts with `git-upload-pack ` (with the trailing space).
- Requires `target == .host(_)` and `forwardedFrom == nil`; otherwise the normal flow.
- A fetch is never written to `ApprovalCache`.
- Menu toggle text: `Allow git fetches without Touch ID`; UserDefaults key `allowGitFetches`; default `true`.
- Log outcome text: `✓ fetch`.
- Run tests with `swift test` (toolchain at `/tmp/claude-0/s/221059321071/scratchpad/swift/usr/bin` on this machine).

## Review Focus

1. `GIT_SSH_COMMAND`/`core.sshCommand` adds options (`ssh -o SendEnv=GIT_PROTOCOL host "git-upload-pack 'r'"`) → still a fetch. Test in Task 1.
2. `git push` (`git-receive-pack '…'`) and `git archive --remote` (`git-upload-archive`) → not a fetch. Task 1.
3. Peer argv unreadable (empty) or a non-ssh binary with the same last argument → not a fetch. Task 1.
4. A fetch from an app must not make that app's next push silent. Task 2.
5. Toggle switched off while running → next fetch prompts. Task 2.

---

### Task 1: Recognise a fetch command line

**Files:**
- Modify: `Sources/AgentCore/Requester.swift`
- Test: `Tests/AgentCoreTests/RequesterTests.swift`

**Interfaces:**
- Produces: `public func isGitFetch(arguments: [String]) -> Bool`; `Requester.isGitFetch: Bool` (init param `isGitFetch: Bool = false`, last); `makeRequester(ancestorPathsLeafFirst: [String], peerArguments: [String] = []) -> Requester`.

- [ ] **Step 1: failing tests** in `RequesterTests`:
  - `testFetchCommand`: `isGitFetch(arguments: ["ssh", "git@github.com", "git-upload-pack 'o/r.git'"])` is true; same with `"/usr/bin/ssh"` and with `["ssh", "-o", "SendEnv=GIT_PROTOCOL", "git@github.com", "git-upload-pack 'o/r.git'"]`.
  - `testNotFetch`: false for `git-receive-pack 'o/r.git'`, `git-upload-archive 'o/r.git'`, `["ssh", "host"]`, `[]`, `["ssh"]`, `["/usr/bin/sftp", "host", "git-upload-pack 'o/r.git'"]`, and `["ssh", "git-upload-pack 'o/r.git'", "host"]` (not last).
  - `testMakeRequesterSetsFetch`: `makeRequester(ancestorPathsLeafFirst: ["/usr/bin/ssh", "/usr/bin/git", "/usr/local/bin/herdr"], peerArguments: ["ssh", "git@github.com", "git-upload-pack 'o/r.git'"]).isGitFetch` is true; without `peerArguments` it is false.
- [ ] **Step 2:** `swift test --filter RequesterTests` → fails to compile (`isGitFetch` undefined).
- [ ] **Step 3:** implement; both `return` paths of `makeRequester` set `isGitFetch: isGitFetch(arguments: peerArguments)`.
- [ ] **Step 4:** `swift test` → all pass.
- [ ] **Step 5:** commit "Recognise git fetch command lines".

### Task 2: Approve fetches without prompting

**Files:**
- Modify: `Sources/AgentCore/ApprovalQueue.swift`, `Sources/BitwardenSSHHelper/MenuView.swift` (the exhaustive `switch` in `format`)
- Test: `Tests/AgentCoreTests/ApprovalTests.swift`

**Interfaces:**
- Consumes: `Requester.isGitFetch`.
- Produces: `Decision.fetch`; `ApprovalQueue.init(cache:approver:timeout:allowsGitFetch: @escaping @Sendable () -> Bool = { false })`.

- [ ] **Step 1: failing tests** (helper `fetchContext(target: Target = .host("github.com"), forwardedFrom: String? = nil)` builds a context whose requester has `isGitFetch: true`, app "herdr"):
  - `testFetchApprovedWithoutPrompt`: with `allowsGitFetch: { true }` → `.fetch`, `approver.callCount == 0`.
  - `testFetchNotRemembered`: after a `.fetch`, `decide(context(app: "herdr"))` (not a fetch) → `.approved` and `callCount == 1`.
  - `testFetchPromptsWhenDisabled`: default init → `.approved`, `callCount == 1`.
  - `testFetchToggleReadEachTime`: a `@Sendable` lock-protected flag starting true; first decide `.fetch`, set false, second decide `.approved`.
  - `testFetchWithoutHostPrompts`: `target: .unknownHost` → `.approved`, `callCount == 1`.
  - `testForwardedFetchPrompts`: `forwardedFrom: "jump"` → `.approved`, `callCount == 1`.
- [ ] **Step 2:** `swift test --filter ApprovalTests` → compile failure.
- [ ] **Step 3:** add `case fetch` to `Decision`; first line of `decide`: return `.fetch` when `isGitFetch`, target is `.host`, not forwarded and `allowsGitFetch()`. In `MenuView.format` add `case .fetch: outcome = "✓ fetch"`.
- [ ] **Step 4:** `swift test` → all pass.
- [ ] **Step 5:** commit "Approve git fetches without prompting".

### Task 3: Wire the app and document it

**Files:**
- Modify: `Sources/BitwardenSSHHelper/PeerProcess.swift`, `AppModel.swift`, `MenuView.swift`, `README.md`, `docs/design.md`

**Interfaces:**
- Consumes: `makeRequester(ancestorPathsLeafFirst:peerArguments:)`, `ApprovalQueue(…, allowsGitFetch:)`.
- Produces: `AppModel.allowGitFetches: Bool` (published), `AppModel.setAllowGitFetches(_:)`.

- [ ] **Step 1:** `PeerProcess`: `private func arguments(of pid: pid_t) -> [String]` via `sysctl([CTL_KERN, KERN_PROCARGS2, pid])`: buffer size from `KERN_ARGMAX`; layout is `Int32 argc`, exec path NUL-terminated, NUL padding, then `argc` NUL-terminated strings. Return `[]` on any failure or truncation. Pass it as `peerArguments` for the peer pid.
- [ ] **Step 2:** `AppModel`: key `allowGitFetches`, default true; `setAllowGitFetches(_:)` stores it and updates the published value; the queue gets `allowsGitFetch: { [defaults] in defaults.object(forKey: "allowGitFetches") as? Bool ?? true }`.
- [ ] **Step 3:** `MenuView`: `Toggle("Allow git fetches without Touch ID", …)` under "Remember approvals".
- [ ] **Step 4:** README: describe the behaviour, add a verify step (`git fetch` over SSH: no prompt, log "✓ fetch"; `git push`: prompt), and both known gaps from the spec. `docs/design.md`: add the rule to "Approval".
- [ ] **Step 5:** `swift build` and `swift test` pass on Linux (app sources are `#if os(macOS)`); macOS build to be checked by the user with `make app`.
- [ ] **Step 6:** commit "Read peer arguments, add git fetch toggle and docs".
