# Tern SSH 主机管理

面向 [Tern](https://stencil.so/tern) 的社区插件，参考 [Tabby](https://tabby.sh/) 的连接配置与快捷选择方式。通过可搜索的窗口管理直连主机和跳板机、测试连接和打开终端标签页。

[English](README.md)

## 安装与使用

在运行 Tern 的桌面电脑上从 GitHub 安装插件。本机需要已有 OpenSSH 客户端（Windows 上为 `ssh.exe`）。

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts
tern plugin list
```

打开 **设置 → 插件**，确认 SSH 主机已启用且状态为就绪。如果需要重新加载，执行 `tern plugin reload tern-ssh-hosts`。

在 macOS 上按 **⌃⌘J**，或在 Windows/Linux 上按 **Ctrl+Alt+J**，即可打开管理面板。也可以点击 Tern 状态栏中的 **SSH 主机**。可按名称、地址或分组搜索，使用上下方向键选择主机并按回车连接。命令面板还提供快捷连接入口，优先显示最近连接的主机。快捷键可在 **设置 → 键盘** 中自定义。界面随 Tern 的语言设置切换中英文，适配深色和浅色主题。

## 管理连接

- **新建和编辑**：填写连接名称、主机地址、SSH 端口、用户名、可选的身份密钥路径及可选密码，使用分组整理主机。
- **钥匙串保存密码**：密码通过 Tern 原生 `tern.secrets` 接口存入系统安全凭据库（macOS 登录钥匙串、Windows 凭据管理器、Linux Secret Service），绝不明文写入 `kv.json` 或 SSH 配置文件。编辑主机时密码留空保持不变，可显式点击**清除**移除，删除主机时同步清理钥匙串中的对应凭据。
- **直连 SSH**：对于本机可直接访问的服务器，选择直连方式。
- **跳板机**：将已保存的主机标记为跳板机，并在另一台主机的连接设置中选用它。跳板机和目标主机各自使用独立的私钥或钥匙串密码，支持多级跳转与混合认证。
- **连接复用**：在 macOS 与 Linux 上默认启用 OpenSSH 连接复用（`ControlMaster auto`、`0700` 短路径 `ControlPath`、`ControlPersist 10m`），二次打开同一主机标签页或配合 `tern-ask` 等工具执行远端命令时可直接复用已有主连接、免重输密码；如个别服务器限制多会话，可按主机单独关闭。
- **连接**：选择保存的主机，即可从本机打开以主机名称命名的 SSH 标签页。在 macOS 与 Linux 上，已保存密码通过 OpenSSH 原生 `SSH_ASKPASS`（`SSH_ASKPASS_REQUIRE=force`）自动填充，无需安装 `sshpass`。
- **测试**：执行带超时的连接与认证检测，且强制禁用连接复用（`ControlMaster no`、`ControlPath none`）以避免假阳性。在 macOS 与 Linux 上，已保存密码的节点也会通过 `SSH_ASKPASS` 实际校验认证；未保存密码、需要密钥口令或首次确认主机密钥时，请使用正常连接流程完成交互认证。
- **删除**：从本机保存的连接列表中移除主机配置，并同步清理系统钥匙串中保存的密码。

## 工作机制

插件使用本机已有的 OpenSSH 客户端，通过 `ssh -F` 指定独立的 SSH 配置文件。Tern 在本机打开终端，macOS 和 Linux 使用 Tern 的原生 `tern ssh` 封装，Windows 使用 `ssh.exe`。连接引用包含对应跳板链、身份密钥路径以及（非测试 POSIX 连接且开启复用时）`ControlMaster` 参数的不可变配置快照，各级跳板通过 OpenSSH 的标准输入输出转发（`ssh -W`）连接。编辑已保存的主机配置不会改变现有终端的连接路径。

主机元数据保存在本机 KV 存储中，不包含任何密码；密码仅存于系统钥匙串（`tern.secrets`）。在 macOS 和 Linux 上使用已保存密码连接或测试时，插件在 `umask 077` 下创建临时 `0700` 运行目录，通过标准输入写入 `0600` 一次性逐跳凭据文件，并通过 `SSH_ASKPASS` 与 `SSH_ASKPASS_REQUIRE=force` 供 OpenSSH 读取——密码不会出现在命令行参数（`ps`）、`kv.json` 或 `ssh-*.config` 中。每一跳的凭据文件被读取后立即删除，运行目录会在测试结束、定时器到期或插件卸载时清理。

非测试模式下，macOS 与 Linux 的 `ControlPath` 使用位于 `/tmp`（或 Linux 上较短的 `$XDG_RUNTIME_DIR`）下的用户私有 `0700` 短目录，搭配路由哈希与 `%C`，确保展开后的 Unix 域套接字路径远低于 macOS 的 104 字节上限。连接测试始终强制设置 `ControlMaster no` 和 `ControlPath none`，避免误复用已有连接。

连接使用 OpenSSH 正常的主机密钥校验与本地认证机制，支持 SSH Agent 和身份密钥。首次连接尚未信任的主机（`StrictHostKeyChecking ask`）或遇到私钥口令、二次验证提示时，askpass 辅助脚本不会误填主机密码，而是将提示转回终端 `/dev/tty` 由用户交互确认；连接测试强制 `StrictHostKeyChecking yes`，首次连接请先通过**连接**信任主机指纹。新建配置时请填写真实的主机名或 IP 地址，插件的独立配置不会继承 `~/.ssh/config` 中的别名和自定义参数。用户已有的 `~/.ssh/config` 保持原样，远端无需安装 Agent。

在 Windows 平台上，OpenSSH 不支持 Unix 域套接字 `ControlMaster` 指令，因此生成配置时会自动跳过相关参数；已保存密码的 `SSH_ASKPASS` 自动填充目前仅支持 macOS 与 Linux，Windows 上会回退为在终端内手动输入密码。

编辑或删除主机后，插件的数据目录仍会保留旧的 SSH 配置快照，以供已经打开的终端使用。快照仅包含连接地址、用户名与密钥文件路径（不含密码）。相关终端全部关闭后，可以清理该目录中不再使用的 `ssh-*.config` 文件。

## 更新和卸载

从 GitHub 更新已安装的插件，执行以下命令。

```sh
tern plugin install https://github.com/codingxxm/tern-ssh-hosts --force
```

卸载插件时执行以下命令。

```sh
tern plugin remove tern-ssh-hosts
```

## 开发

已在 macOS 的 Tern 1.0.3 与 OpenSSH 10.2p1 上验证。Windows 命令生成与跨平台分支已有离线测试覆盖，Windows 和 Linux 桌面环境仍有待实机验证。

在本地源码目录执行 `tern plugin install "$PWD"` 安装开发版。使用 Lua 5.4 和 POSIX shell，在仓库根目录运行离线测试。

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

[MIT 许可证](LICENSE) · Tern 的独立社区插件。
