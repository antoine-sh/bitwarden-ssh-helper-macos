# Git fetches without Touch ID — design

Status: approved 2026-12-15.

## Why

Background tools that poll git remotes (herdr, IDEs) open a new SSH connection
for every `git fetch`. Each one needs a signature, so the Touch ID sheet keeps
appearing, and returns after every lock and every remember window.

## Goal, non-goals

- **Goal:** git fetches are signed without a prompt; every push, commit
  signature, plain `ssh` session and anything else still prompts.
- **Non-goal:** stopping a same-user process that pretends to be a fetch. The
  helper stays a guardrail, not a security boundary.

## Rule

A sign request is a fetch, and is approved without asking, when all hold:

- the socket peer is `ssh` (executable basename),
- its last argument starts with `git-upload-pack ` (git runs
  `ssh … host "git-upload-pack 'owner/repo.git'"`),
- the request has a destination host (`session-bind` sent; OpenSSH < 8.9 prompts),
- it is not forwarded,
- the menu toggle "Allow git fetches without Touch ID" is on (default on).

A fetch is logged as "✓ fetch" and is never added to the remembered approvals,
so it never covers a later push.

## Approaches

- **Fetch rule in the helper (picked):** automatic, app-independent, keeps the
  prompt on every write and signature.
- Per-app "until lock" rule: also lets pushes through.
- Fetch over HTTPS, push over SSH (git `insteadOf`/`pushInsteadOf`): needs a
  token, does not touch the helper. Worth a README mention.

## How it fits

- `AgentCore`: `isGitFetch(arguments:)` (pure, tested); `Requester.isGitFetch`;
  `Decision.fetch`; `ApprovalQueue` answers `.fetch` first when allowed.
- App: `PeerProcess` reads the peer's argv with `KERN_PROCARGS2`; `AppModel`
  stores the toggle; `MenuView` shows it and the "✓ fetch" outcome.

## Known gaps (README)

- With `ControlMaster` connection sharing, a push can reuse a connection opened
  for a fetch without a prompt.
- Any same-user process can run `ssh` with a fetch command line.
