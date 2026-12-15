# Installation

## Requirements

- macOS 14 or later
- Bitwarden desktop, the `.dmg` build (not the App Store build)
- Xcode command line tools, Swift 5.9+

## Build and install

```bash
make app       # builds build/BitwardenSSHHelper.app, ad-hoc signed
```

```bash
make install   # copies it to /Applications, replacing any existing copy
```

`make clean` removes `build/`. The app has no dependencies outside the system
frameworks.

## What the app sets up on launch

- Creates `~/.bw-ssh-helper/` with mode 0700.
- Listens on `~/.bw-ssh-helper/agent.sock` (mode 0600): this is the socket
  your SSH clients use.
- Picks a random name for Bitwarden's socket, once, stored in the app's
  defaults: `~/.bw-ssh-helper/<32 hex chars>.sock`.
- Runs `launchctl setenv` for apps launched from then on:
  - `SSH_AUTH_SOCK` = the helper's socket,
  - `BITWARDEN_SSH_AUTH_SOCK` = Bitwarden's random socket path.

Bitwarden reads `BITWARDEN_SSH_AUTH_SOCK` only when it starts, so it must start
after the helper. Turn on "Launch at login" in the menu so this holds after
every reboot.

The app never edits your dotfiles; you add the lines below yourself. The same
lines, with copy buttons, are in the menu under "Setup instructions…".

## Configure ssh

Add to `~/.ssh/config`:

```
Host *
    IdentityAgent ~/.bw-ssh-helper/agent.sock

# Only for hosts you forward the agent to (e.g. sudo with your key)
Host myserver
    ForwardAgent ~/.bw-ssh-helper/agent.sock
```

Add to your shell profile (GUI apps get it automatically through `launchctl`):

```bash
export SSH_AUTH_SOCK=~/.bw-ssh-helper/agent.sock
```

Both are needed: git commit signing runs `ssh-keygen -Y sign`, which reads only
`SSH_AUTH_SOCK`, not `IdentityAgent`.

## Configure Bitwarden

In Bitwarden → Settings:

- set "Ask for authorization when using SSH agent" to **Never** (the helper
  asks instead),
- enable Unlock with Touch ID,
- optionally, set the vault timeout to "on system lock".

Then quit and reopen Bitwarden once, so it picks up `BITWARDEN_SSH_AUTH_SOCK`.
If the menu shows "Bitwarden socket not found — restart Bitwarden", Bitwarden
was started before the helper: quit and reopen it.

## Verify it works

1. Install and launch the app, set Bitwarden to Never, restart Bitwarden.
2. `ssh-add -L` lists the Bitwarden keys, with no prompt.
3. `ssh -T git@github.com` shows the Touch ID sheet "approve Terminal → ssh
   using '…' for github.com". Approve and it succeeds. Run it again within
   5 minutes: no prompt, and the log shows "remembered".
4. Lock the screen, unlock, run it again: you are prompted.
5. Cancel the prompt: ssh fails with a permission or agent error, and the log
   shows "denied".
6. Make a signed git commit (`git commit -S`): the prompt says "signing a git
   commit".
7. In a repository with an SSH remote, `git fetch` succeeds with no prompt and
   the log shows "fetch"; `git push` still prompts.
8. Quit Bitwarden, then `ssh-add -L` fails at once, and the menu-bar icon shows
   a warning triangle.
9. Quit the helper, then `ssh -T git@github.com` finds no agent, and ssh does
   not use Bitwarden directly.

## Uninstall

1. Quit the helper (turn off "Launch at login" first).
2. Remove `/Applications/BitwardenSSHHelper.app` and `~/.bw-ssh-helper/`.
3. Remove the lines added to `~/.ssh/config` and your shell profile.
4. Log out and back in: the variables set with `launchctl setenv` last only
   for the login session.
5. Set Bitwarden's SSH authorization setting back to Always and restart it.
