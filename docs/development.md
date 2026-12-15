# Development

## Layout

One Swift package (`Package.swift`, tools 5.9, macOS 14):

| Target | Kind | Holds |
|---|---|---|
| `AgentCore` | library | the agent protocol and every decision; no AppKit, so it is unit-tested |
| `BitwardenSSHHelper` | executable | the app: sockets, process lookup, Touch ID, menu |
| `AgentCoreTests` | tests | tests for `AgentCore` |

### `Sources/AgentCore`

| File | Role |
|---|---|
| `Wire.swift` | agent frames (`AgentFrame`, `Wire`), `SSHReader` / `SSHWriter` for SSH wire types |
| `Messages.swift` | parses requests, list-keys answers, `session-bind`, SSHSIG namespaces, userauth requests |
| `HostKeySignature.swift` | verifies host key signatures (CryptoKit) |
| `RSASignature.swift` | RSA verification through the Security framework |
| `Certificate.swift` | parses OpenSSH certificates and checks host certificates |
| `KnownHosts.swift` | finds a host name for a key in `known_hosts` text |
| `Requester.swift` | originating app, display chain and git fetch detection from a process chain |
| `ProcArgs.swift` | parses a `KERN_PROCARGS2` buffer into argv |
| `SignContext.swift` | `ConnectionState` (bind checks), `SignContext`, `Target`, prompt text |
| `ApprovalCache.swift` | timed approval memory |
| `ApprovalQueue.swift` | `Approver` protocol, `Decision`, the one-at-a-time prompt queue with timeout |
| `ProxySession.swift` | serves one client connection: `MessageChannel`, `ProxyEnvironment` |
| `RequestLog.swift` | the in-memory log of the last requests |
| `UnixSocket.swift` | Unix socket listen/accept/connect, `FDChannel` |

### `Sources/BitwardenSSHHelper`

| File | Role |
|---|---|
| `main.swift`, `App.swift` | entry point; menu-bar extra and setup window |
| `AppModel.swift` | wires the proxy together, accept loop, settings, menu state |
| `Paths.swift` | `~/.bw-ssh-helper`, socket paths, `launchctl setenv` |
| `PeerProcess.swift` | peer PID, parent chain and argv through `sysctl` / `proc_pidpath` |
| `HostDescriber.swift` | reads `~/.ssh/known_hosts`, fingerprints |
| `TouchIDApprover.swift` | `Approver` backed by `LAContext` |
| `LockObserver.swift` | forgets approvals on lock, sleep and user switch |
| `MenuView.swift`, `SetupView.swift` | the menu and the setup instructions window |

`AgentCore` reaches the outside world only through `ProxyEnvironment`
(upstream connection, host naming, callbacks) and `Approver`, which is how the
tests replace Bitwarden and Touch ID.

## Build and test

```bash
swift build
```

```bash
swift test
```

```bash
make app
```

Everything builds on macOS only (it uses Darwin, CryptoKit, Security and
AppKit). `make app` bundles the release binary with `Resources/Info.plist`
into `build/BitwardenSSHHelper.app` and signs it ad hoc.

## Tests

`AgentCore` is built test-first. Notable fixtures:

- `Captured.swift`: `session-bind` payloads and userauth data recorded from
  OpenSSH 9.6 for each host key type, a forwarded two-hop connection, and host
  certificates. Regenerate with a local sshd that has one host key of each type
  and an agent that logs what it receives.
- `Support.swift`: test doubles for channels and approvers.
- `ProxySessionTests.swift` runs whole sessions against a fake upstream.

## Conventions

- Behaviour changes update the user docs in this folder and the root README.
- Larger features start with a spec and a plan in `docs/superpowers/`.
- Diagnostics use `os.Logger` with subsystem `local.bitwarden-ssh-helper`;
  nothing is written to disk.
