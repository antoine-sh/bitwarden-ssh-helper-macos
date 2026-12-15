<p align="center"><img src="docs/images/icon.svg" width="128" height="128" alt=""></p>

# BitwardenSSHHelper

A macOS menu-bar app that sits in front of Bitwarden's SSH agent socket and asks for Touch ID before each signature. It shows which app and key are asking, which host the signature is for, and keeps a log of recent requests. Approvals can be remembered for 1, 5 or 15 minutes (default 5) and are forgotten on screen lock, sleep, or "Forget all approvals".

Git fetches over SSH are signed without a prompt, so tools that poll remotes in the background stay quiet. A request counts as a fetch when the process asking is `ssh` running `git-upload-pack`, it names its host, and it is not forwarded. Pushes, commit signing and everything else still prompt, and a fetch never counts as an approval for later requests. Turn this off with "Allow git fetches without Touch ID" in the menu.

## Requirements

- macOS 14 or later
- Bitwarden desktop, the `.dmg` build (not the App Store build)
- Xcode command line tools, Swift 5.9+

## Build and install

```
make app       # builds build/BitwardenSSHHelper.app, ad-hoc signed
make install   # copies it to /Applications, replacing any existing copy
```

## Setup

Add to `~/.ssh/config`:

```
Host *
    IdentityAgent ~/.bw-ssh-helper/agent.sock

# Only for hosts you forward the agent to (e.g. sudo with your key)
Host myserver
    ForwardAgent ~/.bw-ssh-helper/agent.sock
```

Add to your shell profile (GUI apps get it automatically):

```
export SSH_AUTH_SOCK=~/.bw-ssh-helper/agent.sock
```

In Bitwarden → Settings, set 'Ask for authorization when using SSH agent' to Never, enable Unlock with Touch ID, then quit and reopen Bitwarden once.

## Verify it works

1. Install and launch the app, set Bitwarden to Never, restart Bitwarden.
2. `ssh-add -L` lists the Bitwarden keys, with no prompt.
3. `ssh -T git@github.com` shows the Touch ID sheet "approve Terminal → ssh using '…' for github.com". Approve and it succeeds. Run it again within 5 minutes: no prompt, and the log shows "remembered".
4. Lock the screen, unlock, run it again: you are prompted.
5. Cancel the prompt: ssh fails with a permission or agent error, and the log shows "denied".
6. Make a signed git commit (`git commit -S`): the prompt says "signing a git commit".
7. In a repository with an SSH remote, `git fetch` succeeds with no prompt and the log shows "fetch"; `git push` still prompts.
8. Quit Bitwarden, then `ssh-add -L` fails at once, and the menu-bar icon shows a warning triangle (`exclamationmark.triangle.fill`).
9. Quit the companion, then `ssh -T git@github.com` finds no agent, and ssh does not use Bitwarden directly.

## Security model

This app is a convenience and a guardrail, not a security boundary. Any process running as your user can connect to Bitwarden's socket directly and sign without asking while the vault is unlocked. It does protect against abuse of a forwarded agent and makes every signature visible.

Requests from OpenSSH clients older than 8.9 carry no host information: they show as "unknown host" and a forwarded request from such a client cannot be told apart from a local one.

Anything running as you can launch `ssh` with a fetch command line and be signed without a prompt; turn off "Allow git fetches without Touch ID" if that matters to you. With SSH connection sharing (`ControlMaster`), a push can reuse a connection first opened for a fetch and will not prompt.
