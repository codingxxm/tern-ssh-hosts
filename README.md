# SSH Hosts for Tern

[简体中文](README.zh-CN.md)

Save SSH connections, test logins and open terminal tabs from a searchable list. This community plugin for [Tern](https://stencil.so/tern) takes inspiration from [Tabby](https://tabby.sh/). It uses your local OpenSSH client and supports direct connections and chains of jump hosts.

**New in 0.3.0** — Set a default approval policy per destination and mark production hosts. [Ask 6.0.0](https://github.com/codingxxm/tern-ask) can display the saved route and apply these settings when you open a new connection. SSH Hosts also works on its own.

![SSH Hosts manager with grouped example hosts and a jump-host route](docs/screenshots/host-manager.png)

## Install and connect

Install on the desktop running Tern. Make sure OpenSSH is available locally (`ssh.exe` on Windows).

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts
tern plugin list
```

1. Open **Settings → Plugins** and check that SSH Hosts is enabled and **Ready**. If needed, run `tern plugin reload tern-ssh-hosts`.
2. Press **Ctrl+Cmd+J** on macOS or **Ctrl+Alt+J** on Windows and Linux. You can also click **SSH Hosts** in the status bar.
3. Choose **Add host**, enter a name and hostname or IP address, then choose **Save host**. The port defaults to 22. Username, group, private key file and password are optional.
4. Select the host and press **Enter** or click **Connect**. The terminal tab takes the profile name. On the first connection, verify the host key fingerprint before accepting it.

Search by name, address, username, port, group or jump host. Use **↑** and **↓** to select a result. The command palette’s **SSH Hosts · Quick connect** lists up to five recent connections first. Customize shortcuts in **Settings → Keyboard**. The interface follows Tern’s light or dark theme and supports English and Simplified Chinese.

## Manage connections

- **Direct and jump connections.** For a reachable host, keep **Direct connection**. To reach an internal server through a gateway, save the gateway with **Use as a jump host** enabled. Then edit the server and select the gateway under **Connect via**. Each hop can use its own key or saved password.
- **Passwords.** Leave the password field blank when editing to keep the saved password. Choose **Clear** and save to remove it. Deleting a host also requests removal of its password from the system keychain. Change any routes that depend on a jump host before deleting it.
- **Connection sharing.** On macOS and Linux, **Share SSH connections** is on by default. Additional tabs and tools such as Ask can reuse an existing OpenSSH connection. Disable it per host if the server limits concurrent sessions.
- **Test connection.** The test makes a fresh login on every hop and runs `exit 0` with a timeout. It requires trusted host keys. If a step needs interactive authentication, such as a private key passphrase or a one-time code, use **Connect**.

![Editing the jump route, connection sharing, Production flag and Ask default for Orders API](docs/screenshots/edit-host.png)

## Use with Ask 6.0.0

Edit the **destination** profile, select **Ask default**, save it and open a **new connection through SSH Hosts**. Existing tabs keep their original route and settings. In the new terminal, open Ask with **Cmd+Enter** on macOS or **Ctrl+Alt+A** on Windows and Linux.

| Ask default | What happens when you open Ask |
| --- | --- |
| **Ask each time** | The default for new profiles and profiles upgraded from earlier versions. Review each suggested command before it runs. |
| **Allow limited queries** | On macOS and Linux, Ask must first identify the SSH process and successfully probe the background connection. Only the exact queries listed below can run automatically. |
| **Chat only** | Ask opens without command tools and skips the automatic SSH probe. |

Ask 6.0.0 allows exactly `pwd`, `date`, `whoami`, `id`, `uname`, `uname -s` and `uname -a` under limited approval. Additional flags, pipes and compound commands require review.

**Production** shows a warning and disables limited queries and session-wide automatic approval for the matched destination. Enabling it resets **Allow limited queries** to **Ask each time**. The destination supplies the policy, even when the route includes jump hosts.

Check the displayed target before approving. For example, `Edge gateway → Orders API` shows the saved route. Ask labels the hostname reported by SSH separately. If the route is missing, check both plugin versions and open a fresh connection from SSH Hosts. A manual `/ssh` binding in Ask does not inherit the saved profile’s policy.

## How connections and data are handled

- **OpenSSH.** Tern launches `tern ssh` on macOS and Linux or `ssh.exe` on Windows. Each connection uses a separate `ssh -F` configuration snapshot. Jumps use `ssh -W` forwarding. Enter actual hostnames or addresses because the plugin leaves `~/.ssh/config` untouched and does not inherit its aliases or options. No remote agent is required.
- **Profiles.** Tern stores profile metadata locally. Configuration snapshots can contain addresses, usernames and identity file paths. Editing or deleting a profile leaves previous snapshots available to existing terminals. After closing all related tabs, you can remove unused `ssh-*.config` files from the plugin data directory.
- **Passwords.** SSH Hosts uses `tern.secrets` for persistent storage. Passwords stay out of `kv.json`, SSH configuration files and command arguments. On macOS and Linux, a helper uses `SSH_ASKPASS_REQUIRE=force` and `SSH_ASKPASS` for saved passwords during connections and tests. It receives passwords via standard input and creates one-time files with mode `0600` inside a private `0700` directory under `umask 077`. Each file is removed when read. Cleanup also runs after a test, on timer expiry or when the plugin unloads. Interactive prompts such as host key confirmation go to the terminal. Windows users enter passwords interactively.
- **OpenSSH sharing.** On macOS and Linux, shared connections use `ControlMaster auto` and `ControlPersist 10m`. The socket path combines a route hash and `%C` in a private directory under `/tmp` or a suitable Linux `$XDG_RUNTIME_DIR`. The short path accommodates macOS socket limits. Tests set `ControlMaster no` and `ControlPath none` on every hop. SSH Hosts omits sharing settings for normal Windows connections.
- **Ask metadata.** SSH Hosts writes `ask-pane-<id>.json` in its local data directory when it opens a terminal. This file contains the format version, pane ID, generated SSH alias, configuration filename, route display names, production flag and default policy. This file omits passwords and key data. Keep secrets out of display names. Ask checks the pane, alias and configuration path against the running process. SSH Hosts attempts to remove the file when the pane closes.

## Upgrade and uninstall

To upgrade an installed copy from GitHub, run

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts --force
```

To uninstall, run `tern plugin remove tern-ssh-hosts`.

## Development

Install a local checkout with `tern plugin install "$PWD"`. From the repository root, run the offline tests with Lua 5.4 and a POSIX shell.

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

To test the integration on macOS, place the [Ask checkout](https://github.com/codingxxm/tern-ask) in `../tern-ask`. Run this command from the SSH Hosts repository with Python 3 and Tern 1.0.7.

```sh
python3 ../tern-ask/tests/sshhosts_e2e.py "$(mktemp -d)" "$PWD"
```

The test loads both plugins in an isolated Tern session and uses simulated SSH and model responses. It checks the route, production warning and approval flow in both themes. Windows command generation and platform-specific behavior have offline coverage. Windows and Linux desktop testing remains pending.

[MIT License](LICENSE) · Independent community plugin for Tern.
