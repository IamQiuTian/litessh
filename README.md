# LiteSSH

LiteSSH 是 macOS 13 及以上的原生多标签 SSH 客户端。它用 SwiftTerm 显示终端，用系统 OpenSSH 建立连接。

## 下载

从 [GitHub Releases](https://github.com/IamQiuTian/litessh/releases/latest) 下载最新的 Universal 安装包。应用使用临时签名，首次打开时如被 Gatekeeper 拦截，请在 Finder 中右键打开。

## 构建

需要 Xcode 或 Xcode Command Line Tools。开发时可以运行：

```sh
swift run LiteSSH
```

生成可通过 Finder 打开的应用：

```sh
bash scripts/package-macos.sh
```

脚本将应用和 ZIP 放在 `dist/`。加上 `--universal` 可同时构建 Apple Silicon 和 Intel 版本。生成的应用使用临时签名，分发时可按需使用自己的 Developer ID 签名并公证。

## 连接

- 按 `⌘K` 搜索已保存的会话和 SSH Host，或直接输入 `host`、`user@host:port`、`user@[IPv6]:port` 或 `ssh -p 2222 -J bastion user@host`。
- 侧栏按名称、地址或分组筛选。右键可收藏、编辑或在新标签打开会话。点击已打开的会话可切回对应标签。
- 使用 `⌘1` 到 `⌘9` 切换标签，`⌘F` 搜索终端输出。断开连接可保留当前输出，点「重新连接」在同一标签启动新连接。
- OpenSSH 继续使用 `~/.ssh/config`、系统的密钥、ssh-agent 和主机密钥校验。
- 默认每 30 秒发送 OpenSSH 协议保活包，可在会话编辑中调整或设为 0 关闭；快速连接和 SSH Host 别名也会启用。
- 普通密码认证优先于 keyboard-interactive，避免支持两种方式的堡垒机无必要地要求 OTP；服务器确实需要时验证码仍会显示。
- 勾选钥匙串选项可保存密码。检测到 OpenSSH 密码提示时会自动填入一次；堡垒机的验证码、密钥口令和其他键盘交互提示仍直接显示在终端中输入。

## rz / sz

LiteSSH 内置 ZMODEM，本机不需要安装 `lrzsz`；远端仍需提供 `rz`/`sz` 命令。

- 在远端执行 `sz 文件名`。LiteSSH 识别握手后，点状态栏里的「选择下载目录」。同名下载文件会自动改名。
- 直接把文件拖入已连接的终端会自动在远端执行 `rz` 并上传；也可以先手动执行 `rz`，再点「选择上传文件」或拖入文件。
- 传输可从状态栏取消，也可以在终端按 Ctrl+C。

双击会话标签可克隆同一配置的新会话，并插入原标签旁边。

## 测试

`swift test` 验证 SSH 参数解析、会话配置及 ZMODEM。安装 `lrzsz` 后运行与真实 `rz`/`sz` 进程互通的双向传输和取消测试，也可用 `LITESSH_TEST_LRZ` 和 `LITESSH_TEST_LSZ` 指定测试程序。`LITESSH_E2E_SSH_TARGET` 可指定共享本机临时目录的回环 SSH 测试连接。
