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

- **Add and edit:** Save a name, host address, SSH port, username and optional identity key path. Organize hosts using groups.
- **Direct SSH:** Select the direct connection mode for a host you can reach from your own computer.
- **Jump hosts:** Mark a saved host as a jump host and select it in another host's connection settings. Both the jump host and the destination use their own saved connection settings. Multiple jump hosts can be chained.
- **Connect:** Choose a saved host to open a terminal tab named after its profile. SSH handles the authentication and host key prompts in that terminal.
- **Test:** Run a noninteractive SSH connection and authentication check. Hosts that require a password, passphrase, or first-time host key confirmation may need to be opened with **Connect** to complete interactive authentication.
- **Delete:** Remove saved connection profiles from the local list.

![Editing an example SSH host with its group, address, key and jump host settings](docs/screenshots/edit-host.png)

## How it works

SSH Hosts uses the computer's existing OpenSSH client and supplies a separate configuration file with `ssh -F`. Tern opens the terminal locally, using its native `tern ssh` wrapper on macOS and Linux or `ssh.exe` on Windows. The connection references an immutable snapshot containing the SSH jump chain and any identity key paths. Each jump is implemented with OpenSSH standard input/output forwarding (`ssh -W`). Editing a saved profile does not change the route of an existing terminal.

The plugin keeps host profiles on the local computer. Passwords are entered through the SSH terminal, and the plugin does not save them. It uses OpenSSH's normal host key verification and local authentication mechanisms, including SSH agent and identity keys. Enter actual hostnames or IP addresses when creating profiles, because this plugin's independent configuration does not inherit aliases or custom options from `~/.ssh/config`. The file remains untouched, and no remote agent installation is required.

The plugin data directory retains configuration snapshots after profile edits or deletion so existing terminals can keep using their original SSH routes. These files contain connection addresses, usernames and identity file paths. Once all related terminals have closed, unused `ssh-*.config` snapshots may be removed from that directory.

The connection test applies a timeout and checks authentication for the full connection, including each jump host. Authentication or host key errors may call for an interactive connection to complete SSH's login or trust prompts.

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

Verified on macOS with Tern 1.0.1. Windows command generation is covered by offline tests, while Windows and Linux desktop behavior still needs real-environment testing.

Install a local checkout with `tern plugin install "$PWD"`. Run the offline tests from the repository root with Lua 5.4 and a POSIX shell.

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

[MIT License](LICENSE) · An independent community plugin for Tern.
