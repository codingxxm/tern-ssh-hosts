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

- **新建和编辑**：填写连接名称、主机地址、SSH 端口、用户名及可选的身份密钥路径，使用分组整理主机。
- **直连 SSH**：对于本机可直接访问的服务器，选择直连方式。
- **跳板机**：将已保存的主机标记为跳板机，并在另一台主机的连接设置中选用它。跳板机和目标主机各自使用独立的连接配置，支持多级跳转。
- **连接**：选择保存的主机，即可从本机打开以主机名称命名的 SSH 标签页，在终端内完成身份验证与主机密钥确认。
- **测试**：执行非交互式 SSH 连接和身份验证检测。若服务器需要密码、密钥口令或首次确认主机密钥，请使用正常连接流程进行交互认证。
- **删除**：从本机保存的连接列表中移除主机配置。

## 工作机制

插件使用本机已有的 OpenSSH 客户端，通过 `ssh -F` 指定独立的 SSH 配置文件。Tern 在本机打开终端，macOS 和 Linux 使用 Tern 的原生 `tern ssh` 封装，Windows 使用 `ssh.exe`。连接引用包含对应跳板链与身份密钥路径的不可变配置快照，各级跳板通过 OpenSSH 的标准输入输出转发（`ssh -W`）连接。编辑已保存的主机配置不会改变现有终端的连接路径。

主机信息保存在本机。密码在 SSH 终端内输入，插件不保存密码。连接使用 OpenSSH 的正常主机密钥校验与本地认证机制，支持 SSH Agent 和身份密钥。新建配置时请填写真实的主机名或 IP 地址，插件的独立配置不会继承 `~/.ssh/config` 中的别名和自定义参数。用户已有的 SSH 配置文件保持原样，远端无需安装 Agent。

编辑或删除主机后，插件的数据目录仍会保留旧的 SSH 配置快照，以供已经打开的终端使用。快照包含连接地址、用户名与密钥文件路径。相关终端全部关闭后，可以清理该目录中不再使用的 `ssh-*.config` 文件。

连接测试有超时机制，并对包含各级跳板机的完整连接路径进行身份验证检测。如果出现认证或主机密钥错误，可通过正常连接完成 SSH 的交互式登录或信任确认。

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

已在 macOS 的 Tern 1.0.1 上验证。Windows 命令生成已有离线测试覆盖，Windows 和 Linux 桌面环境仍有待实机验证。

在本地源码目录执行 `tern plugin install "$PWD"` 安装开发版。使用 Lua 5.4 和 POSIX shell，在仓库根目录运行离线测试。

```sh
for test in tests/*.lua; do lua "$test" || exit 1; done
```

[MIT 许可证](LICENSE) · Tern 的独立社区插件。
