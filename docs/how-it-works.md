# How it works

## Why it exists

Using SSH keys through the Bitwarden desktop agent is tedious: every use
brings the Bitwarden window to the front and asks for a click. Nothing outside
Bitwarden can answer that prompt: approval only travels over the desktop app's
internal IPC. So the helper turns Bitwarden's prompt off and asks for Touch ID
itself, in front of Bitwarden's socket.

## Architecture

```
ssh / git / IDE ──► helper socket ──(approve)──► Bitwarden socket (random path)
                    ~/.bw-ssh-helper/agent.sock  ~/.bw-ssh-helper/<hex>.sock
                    (IdentityAgent,              (BITWARDEN_SSH_AUTH_SOCK)
                     SSH_AUTH_SOCK)
```

- The helper is a menu-bar-only app (`LSUIElement`), with an optional login
  item (`SMAppService`).
- One thread accepts clients. Each client connection gets its own proxy
  session and its own connection to Bitwarden, opened on first use.
- See [Installation](installation.md#what-the-app-sets-up-on-launch) for the
  sockets and environment variables it sets up.

## Request handling

| Agent message | Action |
|---|---|
| Request identities (list keys) | Forwarded as is; key names are noted for prompts |
| Sign request | Context built, decided, then forwarded or refused |
| Extension `session-bind@openssh.com` | Checked and recorded, then forwarded; refused if a check fails |
| Anything else (add/remove/lock, other extensions) | Refused with `SSH_AGENT_FAILURE` |

Frames larger than 256 KiB close the connection. If Bitwarden cannot be
reached, the request gets `SSH_AGENT_FAILURE` and the menu shows "Bitwarden
socket not found".

While a sign request waits for its decision, the helper keeps reading from the
client. A client that disconnects cancels its request: the prompt is
withdrawn and the request is denied.

## The sign context

For each sign request the helper gathers:

### Requester

The peer PID of the socket (`LOCAL_PEERPID`), then its parent chain, up to 32
processes. The **originating app** is the nearest ancestor whose path contains
`.app/Contents/MacOS/`, named after the outermost `.app` in that path (so
tools inside Xcode.app and helper apps count as their parent app); else the
top ancestor below launchd. The chain shown in the prompt hides `login` and
shells, e.g. "Terminal → git → ssh". The peer's argv is read with
`KERN_PROCARGS2` to spot git fetches.

### Target

- An SSHSIG blob (`ssh-keygen -Y sign`): namespace `git` is "git signing";
  any other namespace is shown, keeping only letters, digits and `@._+-`
  (others become `?`), cut to 48 characters.
- Otherwise, a login: the host proven by `session-bind` (below), or "unknown
  host".

### Key name

The key comment from the last list-keys answer, else the key's `SHA256:`
fingerprint.

### Forwarded origin

Set when any `session-bind` on the connection had `is_forwarding`. The origin
is the host of the first bind, if it verified, else "an unknown host".

## Session bind

Modern OpenSSH (8.9+) sends `session-bind@openssh.com` on the agent connection
after key exchange. It carries the server's host key, the session ID, the
host's signature over the session ID, and an `is_forwarding` flag. A forwarded
agent gets one bind per hop.

The helper checks each bind as OpenSSH's own agent does, and refuses it when:

- the host key's signature over the session ID does not verify,
- the session ID is over 128 bytes,
- the session ID is already bound to a different host key,
- a bind for authentication (not forwarding) came earlier,
- there are already 16 binds.

After a refused bind, the connection's binds are no longer trusted: later
requests show "unknown host" and the origin becomes unknown. The forwarding
flag is still kept.

Supported host key signatures: Ed25519, ECDSA P-256/384/521, and RSA of 2048
bits or more with SHA-256 or SHA-512 (CryptoKit, and the Security framework for
RSA). Anything else (SHA-1 RSA, short RSA, DSA) fails the check.

## Identifying the host

A login's host is shown only when the data to sign is a public-key userauth
request for the same session ID as the last verified bind, and, for
`publickey-hostbound-v00@openssh.com`, names the same host key. A userauth
request for another session is refused without a prompt.

"Unknown host" when no bind proves the host: none sent, a refused bind earlier
on the connection, or a forwarded hop that did not bind onward.

The host key is then named from `~/.ssh/known_hosts`:

- **Plain key:** the first name on a non-hashed line for that key, skipping
  patterns with `*` or `?`; `[host]:port` shows as `host:port`.
- **Host certificate:** the certified key must have signed the session ID.
  The name is the first principal covered by a `@cert-authority` line for the
  certificate's CA, as `ssh` checks it: a host certificate, valid now, with
  principals and no critical options, its CA signature verified. Without a
  trusted CA, a plain line for the certified key names it.
- **Revoked:** a key or CA on a `@revoked` line gets no name.
- **No match:** the key's `SHA256:` fingerprint (for a certificate, of the key
  it certifies, as `ssh-keygen -l` shows).

## Deciding

In order:

1. **Git fetch:** the requester is `ssh` running `git-upload-pack`, the target
   is a host, the request is not forwarded, and the toggle is on → signed,
   logged as "fetch", not remembered.
2. **Remembered:** an unexpired approval for (key, target, originating app,
   forwarded origin) → signed. Never for an unknown forwarded origin.
3. **Prompt:** queued behind any prompt already showing. When its turn comes it
   checks the memory again, then prompts (60 s timeout). An approval is
   remembered unless remembering is Off, the origin is unknown, or the client
   went away.

Every decision is added to the menu's log.

## Bitwarden behaviour relied on

Checked against `bitwarden/clients` `main` in December 2026:

- The .dmg build's socket defaults to `~/.bitwarden-ssh-agent.sock` and honours
  `BITWARDEN_SSH_AUTH_SOCK` at start; the socket is mode 0600 and accepts any
  client.
- The prompt setting has three values: Always (default), Never,
  RememberUntilLock.
- When the vault is locked, listing keys works; a sign request brings the
  window up and waits up to 60 s for an unlock.
