# Tern SSH 主机管理

[English](README.md)

保存 SSH 连接、测试登录，搜索主机后直接打开终端标签页。这个 [Tern](https://stencil.so/tern) 社区插件参考了 [Tabby](https://tabby.sh/) 的主机管理方式，使用本机 OpenSSH 客户端，支持直连和多级跳板。

**0.3.0 新增**　可以按目标主机设置默认审批方式，标记生产环境。通过 SSH 主机新建连接后，[Ask 6.0.0](https://github.com/codingxxm/tern-ask/blob/main/README.zh-CN.md) 可以显示连接路径并应用这些设置。SSH 主机也可单独使用。

![SSH 主机管理面板中的分组和跳板路径示例](docs/screenshots/host-manager.png)

## 安装并连接

在运行 Tern 的桌面电脑上安装插件。请确认本机已安装 OpenSSH 客户端，Windows 上为 `ssh.exe`。

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts
tern plugin list
```

1. 打开 **设置 → 插件**，确认「SSH 主机」已启用且状态为「就绪」。如需重新加载，可执行 `tern plugin reload tern-ssh-hosts`。
2. 在 macOS 上按 **⌃⌘J**，在 Windows 或 Linux 上按 **Ctrl+Alt+J**。也可点击状态栏中的「SSH 主机」。
3. 点击「添加主机」，填写名称、主机名或 IP 地址，然后点「保存主机」。端口默认为 22。用户名、分组、私钥文件和密码均可选填。
4. 选择主机，按回车或点击「连接」。新终端标签页以主机配置名称命名。首次连接时，请先核对主机密钥指纹再确认。

可按名称、地址、用户名、端口、分组或跳板机搜索，用 **↑** 和 **↓** 选择结果。命令面板中的「SSH 主机 · 快速连接」会优先显示最近使用的最多 5 个连接。快捷键可在 **设置 → 键盘** 中自定义。界面支持简体中文和英文，跟随 Tern 的深浅色主题。

## 管理连接

- **直连和跳板机。** 本机可直接访问的服务器保留「直接连接」即可。若需经网关访问内网服务器，先在网关配置中开启「设为跳板机」并保存，再编辑目标服务器，在「通过跳板机连接」中选择该网关。每一跳均可单独使用私钥或已保存的密码。
- **密码。** 编辑时留空会保留原密码。要移除密码，点击「清除」并保存。删除主机时，插件也会请求移除系统钥匙串中的对应密码。若要删除仍被使用的跳板机，请先修改依赖它的连接。
- **连接复用。** macOS 和 Linux 默认开启「启用 SSH 连接复用」。新标签页和 Ask 等工具可以复用已有的 OpenSSH 连接。如果服务器限制并发会话，可按主机关闭此选项。
- **测试连接。** 插件会逐跳重新登录并在目标上执行 `exit 0`，超时后结束测试。测试要求各跳主机密钥已受信任。如果需要输入私钥口令、一次性验证码等，请使用「连接」。

![为 Orders API 设置跳板路径、连接复用、生产环境和 Ask 默认权限](docs/screenshots/edit-host.png)

## 配合 Ask 6.0.0 使用

编辑**目标主机**，在「Ask 默认权限」中选择策略，保存后**从 SSH 主机重新建立连接**。已打开的标签页会沿用原有路径和设置。在新终端中，macOS 按 **⌘Enter** 打开 Ask，Windows 和 Linux 按 **Ctrl+Alt+A**。

| Ask 默认权限 | 打开 Ask 时的行为 |
| --- | --- |
| 逐条确认 | 新建配置和旧版升级后的默认值。执行前逐条审阅建议的命令。 |
| 受限自动执行 | 仅限 macOS 和 Linux。Ask 必须先识别 SSH 进程并成功探测后台通道，才会自动执行下方列出的完整命令。 |
| 仅对话 | Ask 不启用命令执行工具，跳过自动 SSH 探测。 |

Ask 6.0.0 的受限自动执行仅接受 `pwd`、`date`、`whoami`、`id`、`uname`、`uname -s` 和 `uname -a`。添加其他参数、使用管道或组合命令仍需确认。

开启「**生产环境**」后，Ask 会为匹配到的目标显示警告，并禁用「受限自动」和「本次会话全部允许」。此前若选择了「受限自动执行」，开启生产标记会将其重置为「逐条确认」。即使途经多台跳板机，权限策略也取自最终的目标主机。

审批前请核对执行目标。例如，`Edge gateway → Orders API` 表示保存的连接路径，Ask 会单独标明 SSH 探测返回的主机名。若路径未显示，请检查两个插件的版本，并从 SSH 主机打开新连接。在 Ask 中使用 `/ssh` 手动指定的目标不会继承已保存配置的权限。

## 连接机制与数据存储

- **OpenSSH。** Tern 在 macOS 和 Linux 上使用 `tern ssh`，在 Windows 上使用 `ssh.exe`。每个连接都通过 `ssh -F` 指定独立配置快照，逐跳使用 `ssh -W` 转发。插件保留 `~/.ssh/config` 原样，不继承其中的别名和选项，因此请填写真实主机名或地址。远端无需安装 Agent。
- **主机配置。** Tern 在本机保存主机元数据。配置快照可能包含地址、用户名和私钥文件路径。编辑或删除主机后，旧快照仍可供现有终端使用。关闭相关标签页后，可从插件数据目录清理不再使用的 `ssh-*.config` 文件。
- **密码。** SSH 主机使用 `tern.secrets` 持久保存密码。密码不会写入 `kv.json`、SSH 配置或命令行参数。macOS 和 Linux 上，连接与测试通过 `SSH_ASKPASS_REQUIRE=force` 和 `SSH_ASKPASS` 使用已保存的密码。辅助程序从标准输入接收密码，在 `umask 077` 下创建私有目录（`0700`）和逐跳使用的一次性文件（`0600`）。文件读取后立即删除，测试结束、定时器到期或插件卸载时也会清理。主机密钥确认等交互提示会转回终端。Windows 用户需在终端手动输入密码。
- **OpenSSH 连接复用。** macOS 和 Linux 上启用复用时，配置使用 `ControlMaster auto` 和 `ControlPersist 10m`。套接字路径由路由哈希和 `%C` 组成，放在 `/tmp` 或 Linux 上合适的 `$XDG_RUNTIME_DIR` 下的私有目录中。短路径用于适配 macOS 的套接字路径限制。连接测试逐跳使用 `ControlMaster no` 和 `ControlPath none`。Windows 上的普通连接不写入复用设置。
- **Ask 联动数据。** 每次打开终端时，SSH 主机会在本机插件数据目录写入 `ask-pane-<id>.json`。文件包含格式版本、窗格 ID、生成的 SSH 别名、配置文件名、连接路径上的显示名称、生产标记和默认权限，不包含密码或密钥。请勿在显示名称中填写敏感信息。Ask 会根据运行中的进程核对窗格、别名和配置路径。窗格关闭时，SSH 主机会尝试删除该文件。

## 更新与卸载

从 GitHub 更新已安装的插件，可执行以下命令。

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts --force
```

要卸载插件，执行 `tern plugin remove tern-ssh-hosts`。

## 开发与测试

在本地源码目录执行 `tern plugin install "$PWD"` 安装开发版。使用 Lua 5.4 和 POSIX Shell，在仓库根目录运行离线测试。

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

在 macOS 上验证两个插件的联动时，将 [Ask 源码](https://github.com/codingxxm/tern-ask) 放在 `../tern-ask`，使用 Python 3 和 Tern 1.0.7，从 SSH 主机仓库根目录执行以下命令。

```sh
python3 ../tern-ask/tests/sshhosts_e2e.py "$(mktemp -d)" "$PWD"
```

联动测试在隔离的 Tern 会话中加载两个插件，模拟 SSH 连接和模型回复，分别以深浅色主题验证连接路径、生产环境警告和审批流程。Windows 命令生成和跨平台分支已有离线测试覆盖，Windows 和 Linux 桌面环境仍待实机验证。

[MIT 许可证](LICENSE) · Tern 独立社区插件。
