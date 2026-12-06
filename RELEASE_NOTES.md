LiteSSH 0.2.0 是首个公开测试版。

## 内容

- 原生 macOS 多标签 SSH 终端，使用系统 OpenSSH、SSH Config、密钥和跳板配置
- 快速连接、会话分组、收藏、搜索和标签快捷键
- 支持 ZMODEM `rz` / `sz` 上传下载、进度展示、取消和同名文件保留
- 支持密码存入 macOS 钥匙串
- Universal 应用包包含 Apple Silicon (`arm64`) 和 Intel (`x86_64`) 切片，最低 macOS 13

## 验证

- 20/20 项 Swift 测试通过，包含真实回环 SSH 的 ZMODEM 双向传输
- Apple Silicon macOS 实机验证快速连接、标签切换、查找、收藏持久化、上传、下载、取消和断开重连
- Intel 切片已通过架构和签名校验，但未在 Intel 实机启动

应用使用临时签名。首次打开时如被 Gatekeeper 拦截，请在 Finder 中右键打开，或自行使用 Developer ID 重新签名并公证。
