<p align="center"><img src="docs/images/icon.svg" width="128" height="128" alt=""></p>

# BitwardenSSHHelper

A macOS menu-bar app that sits in front of Bitwarden's SSH agent socket and asks for Touch ID before each signature. It shows which app and key are asking, which host the signature is for, and keeps a log of recent requests. Approvals can be remembered for 1, 5 or 15 minutes (default 5) and are forgotten on screen lock, sleep, or "Forget all approvals".

Git fetches over SSH are signed without a prompt, so tools that poll remotes in the background stay quiet. A request counts as a fetch when the process asking is `ssh` running `git-upload-pack`, it names its host, and it is not forwarded. Pushes, commit signing and everything else still prompt, and a fetch never counts as an approval for later requests. Turn this off with "Allow git fetches without Touch ID" in the menu.

## Quick start

```bash
make install
```

Launch the app, add the lines from its "Setup instructions…" menu item to
`~/.ssh/config` and your shell profile, set Bitwarden's "Ask for authorization
when using SSH agent" to Never, then restart Bitwarden.

Requires macOS 14+, the Bitwarden desktop `.dmg` build, and Swift 5.9+.

## Documentation

- [Installation](docs/installation.md): build, setup, verify, uninstall
- [Usage](docs/usage.md): the prompt, the menu, remembered approvals, git fetches
- [Security](docs/security.md): what it protects against and its known limits
- [How it works](docs/how-it-works.md): request handling, session-bind, host names
- [Development](docs/development.md): code layout, build and tests

## Security in one line

This app is a convenience and a guardrail, not a security boundary: any
process running as you can talk to Bitwarden's socket directly. See
[Security](docs/security.md).
