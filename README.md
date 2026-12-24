# SSH Hosts for Tern

A community plugin for [Tern](https://stencil.so/tern) inspired by [Tabby](https://tabby.sh/)'s saved SSH profiles and quick connection launcher. Manage direct connections and jump hosts, test logins, and open terminal tabs from a searchable window.

[简体中文](README.zh-CN.md)

![SSH Hosts manager with grouped example hosts and the selected production server’s jump-host route](docs/screenshots/host-manager.png)

## Install and use

Install from GitHub on the desktop computer running Tern. OpenSSH must be available locally (`ssh.exe` on Windows).

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts
tern plugin list
```

In **Settings → Plugins**, check that SSH Hosts is enabled and **Ready**. If needed, reload with `tern plugin reload tern-ssh-hosts`.

Press **Ctrl+Cmd+J** on macOS or **Ctrl+Alt+J** on Windows/Linux to open the management panel. You can also click **SSH Hosts** in Tern's status bar. Search by name, address or group, use the arrow keys to select a host, then press Enter to connect. The command palette also offers a quick picker that lists recent connections first. Shortcuts can be customized in **Settings → Keyboard**. The interface follows Tern's locale, with English and Simplified Chinese support, and adapts to the light and dark themes.

## Manage connections

- **Add and edit:** Save a name, host address, SSH port, username, optional private key path, and optional password. Organize hosts using groups.
- **Keychain passwords:** Passwords are stored in your operating system's secure storage via Tern's `tern.secrets` API (macOS Login Keychain, Windows Credential Manager, Linux Secret Service) and are never written to plain `kv.json` or SSH config files. Leaving the password field empty while editing preserves the saved password; use **Clear** to remove it, or delete the host to clean up its keychain entry automatically.
- **Direct SSH:** Select the direct connection mode for a host you can reach from your own computer.
- **Jump hosts:** Mark a saved host as a jump host and select it in another host's connection settings. Both the jump host and the destination use their own saved keys or keychain passwords. Multiple jump hosts can be chained.
- **Connection sharing:** Enabled by default on macOS and Linux (`ControlMaster auto`, short `0700` `ControlPath`, `ControlPersist 10m`) so opening additional tabs to the same host or running helper tools such as `tern-ask` reuses the existing OpenSSH master connection without re-authenticating. Can be toggled off per host if a server restricts multiplexed sessions.
- **Connect:** Choose a saved host to open a terminal tab named after its profile. On macOS and Linux, saved passwords are supplied automatically via OpenSSH `SSH_ASKPASS` (`SSH_ASKPASS_REQUIRE=force`) without external tools such as `sshpass`.
- **Test:** Run a connection and authentication check with a timeout and without reusing existing multiplexed sockets (`ControlMaster no`, `ControlPath none`). On macOS and Linux, hops with saved passwords are also verified via `SSH_ASKPASS`; hosts that require interactive passwords, key passphrases, or first-time host key confirmation need **Connect**.
- **Delete:** Remove saved connection profiles from the local list and delete any associated password from the system keychain.

![Editing an example SSH host with its group, address, key and jump host settings](docs/screenshots/edit-host.png)

## How it works

SSH Hosts uses the computer's existing OpenSSH client and supplies a separate configuration file with `ssh -F`. Tern opens the terminal locally, using its native `tern ssh` wrapper on macOS and Linux or `ssh.exe` on Windows. The connection references an immutable snapshot containing the SSH jump chain, any identity key paths, and (for non-test POSIX connections with sharing enabled) `ControlMaster` settings. Each jump is implemented with OpenSSH standard input/output forwarding (`ssh -W`). Editing a saved profile does not change the route of an existing terminal.

Profile metadata lives in Tern's local KV store and never contains passwords. Saved passwords live only in the system keychain (`tern.secrets`). When connecting or testing on macOS or Linux with saved passwords, the plugin creates a short-lived `0700` runtime directory, writes one-time `0600` per-hop credential files via stdin under `umask 077`, and launches OpenSSH with `SSH_ASKPASS` and `SSH_ASKPASS_REQUIRE=force` — passwords never appear in command-line arguments (`ps`), `kv.json`, or `ssh-*.config`. Each hop's credential file is deleted immediately after OpenSSH reads it, and the runtime directory is cleaned up when a test ends, on timer expiry, or on plugin unload.

For non-test connections on macOS and Linux, `ControlPath` uses a compact user-private `0700` directory under `/tmp` (or a short `$XDG_RUNTIME_DIR` on Linux) with a route hash and `%C` so the expanded Unix domain socket path stays well below macOS's 104-byte `sun_path` limit. Connection tests always force `ControlMaster no` and `ControlPath none` to prevent false positives from already-open connections.

The plugin uses OpenSSH's normal host key verification and local authentication mechanisms, including SSH agent and identity keys. On first connection to an unknown host (`StrictHostKeyChecking ask`), the askpass helper routes host key confirmation, private key passphrase, and 2FA/OTP prompts back to `/dev/tty` in the terminal instead of sending a saved password; connection tests enforce `StrictHostKeyChecking yes` and require the host key to be trusted first. Enter actual hostnames or IP addresses when creating profiles, because this plugin's independent configuration does not inherit aliases or custom options from `~/.ssh/config`. `~/.ssh/config` remains untouched, and no remote agent installation is required.

On Windows, OpenSSH does not support Unix domain socket `ControlMaster` directives, so connection sharing lines are omitted from generated snapshots, and saved-password auto-fill via `SSH_ASKPASS` falls back to interactive terminal password entry.

The plugin data directory retains configuration snapshots after profile edits or deletion so existing terminals can keep using their original SSH routes. These files contain connection addresses, usernames, and identity file paths (never passwords). Once all related terminals have closed, unused `ssh-*.config` snapshots may be removed from that directory.

## Upgrade and uninstall

Run the following command to update an installed copy from GitHub.

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts --force
```

Uninstall with the following command.

```sh
tern plugin remove tern-ssh-hosts
```

## Development

Verified on macOS with Tern 1.0.3 and OpenSSH 10.2p1. Windows command generation and POSIX/Windows branching are covered by offline tests, while Windows and Linux desktop behavior still needs real-environment testing.

Install a local checkout with `tern plugin install "$PWD"`. Run the offline tests from the repository root with Lua 5.4 and a POSIX shell.

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

[MIT License](LICENSE) · An independent community plugin for Tern.
