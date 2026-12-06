LiteSSH 0.2.1 修复堡垒机二次验证码登录。

## 修复

- 保存的 SSH 密码现在只在检测到密码提示时自动填入一次
- 验证码、密钥口令和其他 keyboard-interactive 提示不再被 SSH AskPass 弹窗截走，全部保留在终端中直接输入
- 兼容 `(user@host) Password:`、`user@host's password:`、`Password for user:` 和中文密码提示

## 内容

- 原生 macOS 多标签 SSH 终端，使用系统 OpenSSH、SSH Config、密钥和跳板配置
- 快速连接、会话分组、收藏、搜索和标签快捷键
- 支持 ZMODEM `rz` / `sz` 上传下载、进度展示、取消和同名文件保留
- 支持密码存入 macOS 钥匙串
- Universal 应用包包含 Apple Silicon (`arm64`) 和 Intel (`x86_64`) 切片，最低 macOS 13

## 验证

- 23 项 Swift 测试通过，新增密码提示分片、密码/验证码区分和 keyboard-interactive 提示识别测试
- 在打包后的 macOS 应用中连接本地 keyboard-interactive SSH 服务，验证保存密码自动填入、验证码提示留在终端、输入验证码后登录成功

应用使用临时签名。首次打开时如被 Gatekeeper 拦截，请在 Finder 中右键打开，或自行使用 Developer ID 重新签名并公证。
