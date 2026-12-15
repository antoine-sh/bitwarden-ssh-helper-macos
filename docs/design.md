# Bitwarden SSH approval proxy for macOS — design

Status: implemented; the macOS app is not yet verified on a Mac.

## Problem

Using SSH keys through the Bitwarden desktop agent is tedious: every use brings
the Bitwarden window to the front and asks for a click (and an unlock if the
vault is locked). Nothing outside Bitwarden can approve its prompt: approval
only travels over the desktop app's internal IPC.

## Goal and non-goal

- **Goal:** fast, visible approval of each SSH use with Touch ID, without
  switching to the Bitwarden window.
- **Non-goal:** being a security boundary against malware running as the same
  user. Bitwarden's socket accepts any same-user client, and macOS offers no
  reliable way for a non-root app to hide it. The README must say so.

What the proxy does protect against:

- abuse of a forwarded agent (`ssh -A`) by a remote host,
- surprise use by tools that call `ssh` behind your back,
- naive malware that follows `SSH_AUTH_SOCK` or the default Bitwarden socket
  path.

## Architecture

```
ssh / git / IDE ──► companion socket ──(approve)──► Bitwarden socket (random path)
                    (IdentityAgent,                  BITWARDEN_SSH_AUTH_SOCK
                     SSH_AUTH_SOCK)
```

**Bitwarden (.dmg build) configuration**

- "Ask for authorization when using SSH agent": **Never**.
- Unlock with Touch ID: on. Vault timeout: on system lock.
- Socket at a random path, generated once and stored in the companion's
  settings. The companion runs `launchctl setenv BITWARDEN_SSH_AUTH_SOCK <path>`
  at login, before Bitwarden starts. If Bitwarden was started without it, the
  menu shows "Bitwarden socket not found" and you restart Bitwarden once.

**Companion**

- Swift menu-bar-only app (`LSUIElement`), login item via `SMAppService`.
- Owns the public agent socket. Clients reach it through both:
  - `IdentityAgent` in `~/.ssh/config`,
  - `SSH_AUTH_SOCK`, set for GUI apps with `launchctl setenv` at login (git
    signing runs `ssh-keygen -Y sign`, which only reads `SSH_AUTH_SOCK`).
- Never edits dotfiles: "Setup instructions…" shows the lines to paste, with
  copy buttons.
- Fails closed: if the companion is not running, ssh fails. No fallback to
  Bitwarden's socket.

## Request handling

| Agent message | Action |
|---|---|
| Request identities (list keys) | Forwarded as is |
| Sign request | Approval, then forwarded |
| Extension `session-bind@openssh.com` | Signature checked, recorded, forwarded; refused if the signature fails, after 16, after a bind for authentication, or if its session ID is already bound to another key (as OpenSSH's agent does) |
| Anything else (add/remove/lock) | Refused with `SSH_AGENT_FAILURE` |

Context gathered for each sign request:

- **Requester:** peer PID from the socket (`LOCAL_PEERPID`), its parent
  chain, and the **originating app**: the nearest ancestor whose path
  contains `.app/Contents/MacOS/` (Terminal, iTerm2, Cursor, Tower; named
  after the outermost `.app`, so tools inside Xcode.app and helper apps do
  not count), else the top ancestor below launchd. The chain shown in the
  prompt hides `login` and shells, e.g. "Terminal → git → ssh".
- **Host:** from the `session-bind@openssh.com` extension sent by modern
  OpenSSH on the same connection. It carries the server's host *key*, the
  session ID and the host's signature over it. The host is shown only when
  that signature verifies and the data to sign is a userauth request for that
  same session (and, for `publickey-hostbound`, that same host key); a userauth
  request for another session is refused without a prompt. The name is looked
  up in `~/.ssh/known_hosts` (non-hashed entries); otherwise the key's
  `SHA256:` fingerprint is shown. "Unknown host" when no bind proves it: none
  sent, a refused bind earlier on the connection, a forwarded hop that did not
  bind onward, or a host key it cannot check (SHA-1 RSA, RSA under 2048
  bits).
- **Host certificates:** the certified key must sign the session ID. The name
  shown is the first principal covered by a `@cert-authority` line for the
  certificate's CA, as `ssh` checks it: a host certificate, valid now, with no
  critical options, its CA signature verified. The port in a `[host]:port`
  pattern is not checked. Without a trusted CA, a plain line for the certified
  key names it; else its fingerprint is shown. A key or CA marked `@revoked`
  gets no name, and `RevokedHostKeys` files are not read.
- **Git signing:** the data to sign is an SSHSIG blob with namespace `git`.
- **Forwarded:** the `is_forwarding` flag of `session-bind`, kept even when
  that bind is refused (the flag is not signed, but claiming it only brings
  more prompts). The origin is the host of the first bind, if it verified.
- **Key name:** the key comment from the list response, else the fingerprint.

## Approval

- **Prompt:** the system Touch ID sheet (`LAContext`,
  `.deviceOwnerAuthentication`, so the password works when Touch ID is not
  available). The reason text carries the context, e.g.
  *"Cursor → ssh wants to use 'GitHub' for github.com"*.
- **Remembering:** an approval covers *(key, host or "git signing",
  originating app)* for 5 minutes. The duration is set in the menu: Off / 1 /
  5 / 15 min. All approvals are forgotten on screen lock, on sleep and on
  "Forget all approvals".
- **Git fetches:** a sign request is approved without a prompt, and not
  remembered, when the socket peer is `ssh`, its last argument starts with
  `git-upload-pack ` (argv read with `KERN_PROCARGS2`), the request has a host
  and is not forwarded. Menu toggle "Allow git fetches without Touch ID",
  default on. Logged as "fetch".
- **Forwarded requests:** remembered per origin host (the key also holds the
  origin, so an approval never covers local requests or another host), except
  when the origin is unknown; labelled
  "a forwarded request from host X, which says it is for host Y": the remote
  host sends the destination, so the prompt does not vouch for it.
- **Client text in the prompt:** an SSHSIG namespace keeps only letters,
  digits and `@._+-` (others become `?`) and is cut to 48 characters.
- **Concurrency:** one prompt at a time; other requests queue. When an approval
  lands, queued requests it covers proceed without a prompt.
- **Timeout:** a prompt unanswered after 60 seconds is denied. Cancel or Escape
  denies. A denial returns `SSH_AGENT_FAILURE`.
- **Locked vault:** the proxy cannot see Bitwarden's lock state. After
  approval Bitwarden brings its window up for unlock (it waits up to 60 s).
  The double prompt is accepted: it happens only on the first use after a lock.

## Menu

- Status: ok, Bitwarden socket not found, cannot open the companion's own
  agent socket, prompt pending.
- Items: last 20 requests (time, app, key, host, approved / denied /
  remembered; in memory only), "Forget all approvals", remember duration,
  "Setup instructions…", "Launch at login", Quit.
- No history on disk; diagnostics go to `os_log`.

## Build and tests

- One Swift package:
  - `AgentCore`: agent wire protocol, `session-bind` parsing and signature
    checks, SSHSIG parsing, approval memory, request queue. Plain Swift, no
    AppKit; CryptoKit for signatures, the Security framework for RSA; built
    test-first, with session-bind data and host certificates recorded from
    OpenSSH 9.6.
  - `BitwardenSSHHelper`: the app: socket server, PID and process-tree lookup,
    `LAContext`, menu.
- `swift test` runs the core's tests, on macOS.
  The app builds on macOS; `make app` bundles it and signs it ad hoc.
- Personal use first, built from source.

## Facts this design relies on

Checked against `bitwarden/clients` `main` in December 2026:

- The .dmg build's socket defaults to `~/.bitwarden-ssh-agent.sock` and honours
  `BITWARDEN_SSH_AUTH_SOCK` at start; the socket is mode 0600 and accepts any
  client.
- The prompt setting has three values: Always (default), Never,
  RememberUntilLock.
- When the vault is locked, listing keys works; a sign request brings the
  window up and waits up to 60 s for an unlock.
