LiteSSH 0.3.0 内置 ZMODEM，客户端不再需要安装 lrzsz 即可完成 `rz` / `sz` 上传下载。

## 新功能与修复

- 内置 Swift ZMODEM 收发端：远端执行 `rz` 后可直接拖拽或选择文件上传，远端执行 `sz` 后可选择目录下载；远端仍需提供 `rz`/`sz` 命令
- 支持多文件、空文件、Unicode/空格文件名、同名下载自动改名、传输进度和取消
- 修复真实 SSH/PTY 中大二进制上传帧乱序、短写和重复 `ZRINIT` 导致的 CRC 错误
- 高延迟 SSH 下上传不再每 10 KiB 等待 ACK，吞吐明显提升
- 下载会先接收到临时 staging 目录，用户慢慢选择下载目录时远端 `sz` 不会超时
- 传输完成后正确恢复远端 shell 提示符和后续终端输出

## 内容

- 原生 macOS 多标签 SSH 终端，使用系统 OpenSSH、SSH Config、密钥和跳板配置
- 快速连接、会话分组、收藏、搜索和标签快捷键
- 支持密码存入 macOS 钥匙串，普通 password 认证优先并保持 30 秒 OpenSSH 协议保活
- Universal 应用包包含 Apple Silicon (`arm64`) 和 Intel (`x86_64`) 切片，最低 macOS 13

## 验证

- 30 项 Swift 测试通过，1 项可选 SSH E2E 因未配置目标跳过
- 使用真实 `lrz`/`lsz` 对端验证上传、下载、多文件、空文件、重复 `ZRINIT`、延迟下载目录、取消和终端输出恢复
- 使用打包后的应用对真实 SSH 主机完成端到端验证：真实 Finder 拖拽上传、目录选择器下载、Unicode/空文件、同名冲突、30 MiB 取消和慢速目录选择均通过，文件 SHA-256 一致
- 传输期间没有本机 `rz`/`sz`/`lrz`/`lsz` 子进程

应用使用临时签名。首次打开时如被 Gatekeeper 拦截，请在 Finder 中右键打开，或自行使用 Developer ID 重新签名并公证。
