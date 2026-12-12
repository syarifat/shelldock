<p align="center">
  <img src="docs/icon.png" width="128" alt="ShellDock icon">
</p>

<h1 align="center">ShellDock</h1>

<p align="center">
  <b>Your servers, keys and shells — docked in one native macOS app.</b><br>
  SSH key manager · <code>~/.ssh/config</code> editor · terminal · SFTP browser · live server monitor
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white">
  <img alt="SwiftUI" src="https://img.shields.io/badge/UI-SwiftUI-0A84FF">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <img src="docs/screenshots/monitor.png" alt="ShellDock monitor dashboard" width="860">
</p>


ShellDock is a small, fully native app that sits on top of the tools macOS already ships: `ssh`, `sftp`, `ssh-keygen` and your own `~/.ssh` folder. No accounts, no cloud sync, no proprietary vault. Your config stays a plain text file you can still edit by hand.

> The interface is in **Bahasa Indonesia**. 🇮🇩

## ✨ Features

### 🔑 SSH keys
- Lists every key pair in `~/.ssh` with type, bits, fingerprint, comment and whether it has a passphrase.
- **Generate** ed25519 keys (optional passphrase), **import** a pasted public key (validated with `ssh-keygen`, private keys rejected).
- **Edit** a key: rename the files (every `IdentityFile` in your config follows), change the comment, add / change / remove the passphrase.
- **Delete** moves the files to the Trash, never a hard delete, and warns when a host still uses the key.
- Private key contents are **never read, shown or sent anywhere**.

### 🖥️ Servers (`~/.ssh/config`)
- Add, edit and remove `Host` entries (HostName, User, Port, IdentityFile).
- **Line-preserving editor**: only the lines you change are rewritten, so comments, ordering and directives it doesn't know stay exactly as they were. New hosts go *before* a catch-all `Host *`.
- A timestamped backup (`config.bak-YYYYMMDD-HHMMSS`) is written before every save; the file stays `600`.
- Hosts in `known_hosts` that have no alias yet are listed with a one-click **Make alias**.

<p align="center"><img src="docs/screenshots/servers.png" alt="Server list" width="760"></p>

### ⌨️ Terminal + 📁 SFTP, one connection
Open any host as **SSH only**, **SFTP only**, or **both**, each with a single icon.

- A real terminal (pty) running `/usr/bin/ssh`, so passphrases, passwords and host-key prompts work as they do in Terminal.app.
- An SFTP browser: navigate, upload (button or drag & drop from Finder), download, new folder, rename, delete.
- The terminal becomes an SSH **ControlMaster**, so SFTP and the monitor reuse that connection: you log in once.

<p align="center"><img src="docs/screenshots/remote.png" alt="Terminal and SFTP in one window" width="760"></p>

### 📊 Live monitor
- One card per server: online / offline, round-trip time, cores, RAM, disk, uptime.
- Meters for **CPU, RAM and disk usage**, plus **network ↑↓** and **disk I/O** rates, refreshed every 5 s.
- Reads `/proc` over SSH. It's **read-only**, and nothing is installed on the server (Linux hosts).
- Thresholds turn a meter amber at 75 % and red at 90 %, always with an icon, never color alone.

### 📜 authorized_keys scripts
Pick a public key and a user, and ShellDock writes a paste-ready POSIX `sh` script that adds the key to `~/.ssh/authorized_keys` on a server: it creates `~/.ssh` with mode 700 and the file with mode 600, and never adds a duplicate. It also writes the matching **revoke** script, which backs up the file first. ShellDock never runs anything on your servers by itself; you paste the script.

<p align="center"><img src="docs/screenshots/keys.png" alt="Key list" width="760"></p>

## 🚀 Install

### Download

1. Grab **`ShellDock.zip`** from the [latest release](https://github.com/syarifat/shelldock/releases/latest). It's a universal build for Apple Silicon and Intel, macOS 14+.
2. Unzip it and drag **ShellDock.app** into **Applications**.
3. The app is not notarized by Apple, so the first launch is blocked. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Or run this once in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/ShellDock.app
   ```

### Build from source

Requires macOS 14+ and Xcode 15+ (or the Swift toolchain).

```bash
git clone https://github.com/syarifat/shelldock.git
cd shelldock
./build-app.sh        # builds a release, signs it ad-hoc, installs /Applications/ShellDock.app
```

The first build takes a few minutes (it compiles SwiftTerm). Add `UNIVERSAL=1` in front to build for both Apple Silicon and Intel.

Run it without installing:

```bash
swift run ShellDock
```

## 🧭 Typical flow

1. **Keys** → *Generate* a key for the new server.
2. **Script Server** → pick that key + the remote user → *Copy*, then paste it into a session on the server (password login, provider console…).
3. **Server** → *Add* a host, choose the key from the menu, *Save*.
4. Click the terminal, folder or split icon to connect. The **Monitor** tab picks the host up automatically.

> 💡 **Passphrase-protected key?** Store it in the macOS Keychain once with
> `ssh-add --apple-use-keychain ~/.ssh/<key>` and add `UseKeychain yes` + `AddKeysToAgent yes` to the host. The monitor can then connect without opening a terminal first.

## 🛡️ Safety by design

| | |
|---|---|
| Private keys | Existence is checked; contents are never read by the app (only `ssh-keygen` touches them, locally). |
| `~/.ssh/config` | Backup before every write, mode 600, untouched lines preserved byte-for-byte. |
| Deleting keys | Moved to the Trash. |
| Servers | Nothing runs on a server unless *you* open a session, use SFTP, or the monitor reads `/proc`. |
| Network | Only the `ssh`/`sftp` connections you open. No telemetry, no update checks. |

Want to try it on a copy of your SSH folder first?

```bash
cp -R ~/.ssh /tmp/ssh-copy
SHELLDOCK_SSH_DIR=/tmp/ssh-copy swift run ShellDock
```

## 🧱 How it's built

```
Sources/
  SSHCore/          # UI-free logic, unit-tested
    SSHConfig.swift   line-preserving ~/.ssh/config parser/writer
    Keys.swift        key listing, generate/import/rename/passphrase via ssh-keygen, known_hosts
    Remote.swift      ControlMaster sessions, sftp batch runner + listing parser
    Monitor.swift     read-only /proc probe + parser
    ServerScript.swift  authorized_keys add/revoke scripts
  ShellDock/        # SwiftUI app
Tests/SSHCoreTests  # 20 tests: config round-trips, scripts run in a real shell, probe on a fake /proc…
```

```bash
swift test
```

## 🗺️ Roadmap ideas

- Port forwarding manager
- Snippets (saved commands) per host
- macOS (non-Linux) metrics in the monitor
- Recursive delete in SFTP

## 🙏 Credits

- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de Icaza, the terminal emulator (MIT).
- OpenSSH, which does all the real work.

## 📄 License

[MIT](LICENSE) © syarifat
