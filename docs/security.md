# Security

## What it is

A convenience and a guardrail, **not a security boundary**. Bitwarden's socket
accepts any client running as your user, and macOS gives a non-root app no
reliable way to hide it. Any process running as you can find the socket and
sign without asking while the vault is unlocked.

## What it protects against

- Abuse of a forwarded agent (`ssh -A`) by a remote host: every forwarded
  request prompts, names the host it came from, and approvals for it are kept
  per origin host.
- Surprise use by tools that call `ssh` behind your back: every signature is
  visible in the prompt and the log.
- Naive malware that follows `SSH_AUTH_SOCK` or Bitwarden's default socket
  path (`~/.bitwarden-ssh-agent.sock`): Bitwarden's socket lives at a random
  path instead.

What the helper refuses outright:

- adding, removing or locking keys, and any other agent message besides
  listing keys, signing and `session-bind@openssh.com`;
- a `session-bind` that fails its checks (see
  [How it works](how-it-works.md#session-bind));
- a login signature for a session other than the one bound on the connection.

It fails closed: if the helper is not running, ssh finds no agent.

## Known limits

### Old OpenSSH clients

Clients older than OpenSSH 8.9 send no `session-bind`. Their requests show as
"unknown host", and a forwarded request from such a client cannot be told
apart from a local one.

### Forwarded requests

The `is_forwarding` flag is not signed. The helper always believes it, because
claiming it only brings more prompts. The destination of a forwarded request
comes from the remote host, so the prompt reports it as a claim.

### Git fetches

- Anything running as you can launch `ssh` with a fetch command line and be
  signed without a prompt. Turn off "Allow git fetches without Touch ID" if
  that matters to you.
- With SSH connection sharing (`ControlMaster`), a push can reuse a
  connection first opened for a fetch and will not prompt.

If you want fetches without the helper's rule, fetch over HTTPS and push over
SSH with git's `url.<base>.insteadOf` and `pushInsteadOf`.

### Host names

- Hashed `known_hosts` entries are not read; the key's fingerprint is shown.
- The port in a `@cert-authority` `[host]:port` pattern is not checked.
- `RevokedHostKeys` files are not read; only `@revoked` lines in
  `~/.ssh/known_hosts` are.

### Locked vault

The helper cannot see Bitwarden's lock state; Bitwarden asks for the unlock
after the Touch ID approval.

## Data kept

- Remembered approvals and the request log are in memory only.
- `~/.bw-ssh-helper/` holds the two sockets.
- The app's defaults hold the Bitwarden socket name, the remember duration and
  the git fetch toggle.
