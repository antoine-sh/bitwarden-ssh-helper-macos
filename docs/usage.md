# Usage

## The Touch ID prompt

Each sign request brings up the system Touch ID sheet (your login password
works too, when Touch ID is not available). The text says who is asking, with
which key, and for what:

| Request | Prompt |
|---|---|
| ssh login | approve Terminal → ssh using 'GitHub' for github.com |
| ssh login, host not proven | approve Terminal → ssh using 'GitHub' for an unknown host |
| git commit signing | approve Terminal → git → ssh-keygen signing a git commit with 'GitHub' |
| other `ssh-keygen -Y sign` | approve Terminal → ssh-keygen signing "file" data with 'GitHub' |
| forwarded agent | approve a forwarded request from server.example, which says it is for github.com, using 'GitHub' |

- **Who:** the app the request comes from (Terminal, iTerm2, Cursor, Tower…),
  then the processes below it. Shells and `login` are hidden.
- **Key:** the key's name in Bitwarden, else its `SHA256:` fingerprint.
- **Host:** the name from `~/.ssh/known_hosts`, else the host key's
  fingerprint, else "an unknown host". See
  [How it works](how-it-works.md#identifying-the-host) for when a host is shown.
- **Forwarded:** the destination of a forwarded request is reported by the
  remote host, so the prompt calls it a claim.

Cancel, Escape, or no answer within 60 seconds denies the request; the client
gets an agent failure. Only one prompt shows at a time: other requests wait
their turn, and if an approval covers them they go through without a prompt.

If the Bitwarden vault is locked, Bitwarden asks you to unlock it after you
approve. It waits up to 60 seconds. This double prompt happens only on the
first use after a lock.

## Remembered approvals

An approval is remembered for the same key, the same target (host, or "git
signing", or the signature namespace), and the same originating app. A
forwarded approval also needs the same origin host, so it never covers a local
request or another host; a forwarded request from an unknown origin is never
remembered.

The duration is set under "Remember approvals": Off, 1, 5 (default) or
15 minutes. Changing it forgets every approval. All approvals are also
forgotten when:

- the screen locks or the display sleeps,
- the Mac sleeps,
- you switch to another user,
- you choose "Forget all approvals".

## Git fetches

Git fetches over SSH are signed without a prompt, so tools that poll remotes in
the background stay quiet. A request counts as a fetch when all hold:

- the process connected to the socket is `ssh`,
- its last argument starts with `git-upload-pack ` (what git runs to fetch),
- the request names its host (OpenSSH 8.9 or later),
- it is not forwarded.

Pushes, commit signing and everything else still prompt. A fetch is never
remembered, so it never covers a later push. Turn this off with "Allow git
fetches without Touch ID" in the menu (on by default). See
[Security](security.md#git-fetches) for its limits.

## The menu

The menu-bar icon shows the state:

| Icon | Menu text | Meaning |
|---|---|---|
| key | Ready | working |
| Touch ID | Waiting for approval… | a prompt is showing |
| warning triangle | Bitwarden socket not found — restart Bitwarden | Bitwarden is not running, or was started before the helper |
| warning triangle | Cannot open agent socket ~/.bw-ssh-helper/agent.sock | the helper could not create its own socket |

The Bitwarden socket is checked every 10 seconds, and after every failed
request.

Below the status, the last 20 requests, newest first:

```
14:02  Terminal  GitHub → github.com  ✓ approved
```

The outcome is one of `✓ approved`, `✓ remembered`, `✓ fetch`, `✗ denied`.
The log is kept in memory only and is lost when the app quits.

Then:

- **Forget all approvals**
- **Remember approvals**: Off / 1 / 5 / 15 min
- **Allow git fetches without Touch ID**
- **Setup instructions…**: the lines to add to `~/.ssh/config` and your
  shell profile, with copy buttons
- **Launch at login**
- **Quit**: ssh then finds no agent; it does not fall back to Bitwarden's
  socket.

Diagnostics go to the unified log, subsystem `local.bitwarden-ssh-helper`:

```bash
log stream --predicate 'subsystem == "local.bitwarden-ssh-helper"'
```
