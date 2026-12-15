<p align="center"><img src="docs/images/icon.svg" width="128" height="128" alt=""></p>

# BitwardenSSHHelper

**Touch ID for every SSH signature from your Bitwarden keys, without the Bitwarden window popping up.**

<p align="center"><img src="docs/images/login.gif" width="720" alt="Illustration: running ssh in Terminal brings up a Touch ID sheet naming the app, key and host; after approval ssh logs in and the menu-bar log shows the request."></p>
<p align="center"><sub>Illustration of the flow, not a screen recording.</sub></p>

## What it does

Bitwarden can keep your SSH keys and act as an SSH agent, but each time a key
is used it brings its own window to the front and waits for a click. If you
use SSH all day (git, servers, an IDE that fetches in the background), that
gets old fast.

BitwardenSSHHelper is a small menu-bar app that sits between your SSH tools
and Bitwarden. Before a key is used, it shows the standard macOS Touch ID
sheet. The sheet tells you:

- **who is asking**: the app the request came from, such as Terminal, Cursor
  or Tower, and the command it ran;
- **which key**: its name in Bitwarden;
- **what for**: the server you're logging in to, a git commit being signed, or
  a request coming through a forwarded agent.

Touch your finger and the request goes through. You don't have to switch to
Bitwarden.

A few things keep the prompts down:

- **Remembered approvals.** Once you approve an app, key and host, the same
  request goes through without asking for 1, 5 or 15 minutes (you choose; the
  default is 5). Locking the screen, putting the Mac to sleep, or choosing
  "Forget all approvals" clears them.
- **Quiet git fetches.** `git fetch` over SSH doesn't prompt, so tools that
  poll your remotes stay silent. Pushes and commit signing still ask. You can
  turn this off in the menu.
- **A request log.** The menu lists the last 20 requests and how each one was
  answered.

## Install

You need macOS 14 or later, the Bitwarden desktop app from the `.dmg` (not the
App Store version), and the Xcode command line tools.

1. Build the app and copy it to `/Applications`:

   ```bash
   make install
   ```

2. Open **BitwardenSSHHelper** from `/Applications`. A key icon appears in the
   menu bar. Turn on **Launch at login** in its menu.

3. Point SSH at the helper by adding this to `~/.ssh/config`:

   ```
   Host *
       IdentityAgent ~/.bw-ssh-helper/agent.sock
       ForwardAgent ~/.bw-ssh-helper/agent.sock
   ```

   and this to your shell profile:

   ```bash
   export SSH_AUTH_SOCK=~/.bw-ssh-helper/agent.sock
   ```

   The menu's **Setup instructions…** window has these lines with copy
   buttons.

4. In Bitwarden → Settings, set **Ask for authorization when using SSH agent**
   to **Never** (the helper asks instead) and turn on **Unlock with Touch ID**.

5. Quit Bitwarden and open it again, so it uses the socket the helper set up.

6. Try it: `ssh -T git@github.com` should bring up the Touch ID sheet.

If the menu says "Bitwarden socket not found", Bitwarden was opened before the
helper: quit and reopen Bitwarden.

## Documentation

- [Installation](docs/installation.md): full setup, agent forwarding, a
  checklist to verify it works, and how to uninstall
- [Usage](docs/usage.md): the prompt, the menu, remembered approvals and git
  fetches
- [Security](docs/security.md): what it protects against and its known limits
- [How it works](docs/how-it-works.md): how requests are checked and how hosts
  are identified
- [Development](docs/development.md): code layout, building and tests

## Security disclaimer

BitwardenSSHHelper is a convenience and a guardrail. **It is not a security
boundary.**

Bitwarden's agent accepts connections from any program running under your
user account. The helper hides Bitwarden's socket at a random path, but it
can't lock it away. Malware running as you can find it and use your keys
without a prompt while the vault is unlocked.

What the helper does give you:

- it shows every signature, so you notice when something uses your keys;
- it guards a forwarded agent (`ssh -A`): a remote server can't use your keys
  without asking you, and the prompt names the server;
- it stops tools from using your keys quietly in the background.

There are some gaps. Clients older than OpenSSH 8.9 don't say which host they
are connecting to. Any local program can pass itself off as a git fetch. A
shared SSH connection (`ControlMaster`) can let a push through without a
prompt. See [Security](docs/security.md) for the full list.

This project is not affiliated with or endorsed by Bitwarden. Use it at your
own risk.
