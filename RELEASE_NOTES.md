LiteSSH 0.2.2 改进堡垒机密码登录和会话保活。

## 修复与改进

- 普通 `password` 认证现在优先于 `keyboard-interactive`：同时支持两种方式且密码登录不需要 OTP 的堡垒机，不会再无必要地要求二次验证码
- 服务器确实要求 keyboard-interactive/OTP 时，验证码提示仍保留在终端中直接输入
- 快速连接、保存会话和 SSH Host 别名统一默认启用 30 秒 OpenSSH 协议保活
- 保活间隔移入会话编辑的「连接」区域，可调整或设为 0 关闭
- 额外的 `PreferredAuthentications` 参数会覆盖 LiteSSH 的默认认证顺序

## 内容

- 原生 macOS 多标签 SSH 终端，使用系统 OpenSSH、SSH Config、密钥和跳板配置
- 快速连接、会话分组、收藏、搜索和标签快捷键
- 支持 ZMODEM `rz` / `sz` 上传下载、进度展示、取消和同名文件保留
- 支持密码存入 macOS 钥匙串
- Universal 应用包包含 Apple Silicon (`arm64`) 和 Intel (`x86_64`) 切片，最低 macOS 13

## 验证

- 24 项 Swift 测试通过
- 在打包后的 macOS 应用中连接同时支持 password 与 keyboard-interactive 的本地 SSH 服务，验证保存密码自动填入后不出现 OTP、可直接登录
- 验证显式 `PreferredAuthentications` 参数不会被默认值覆盖

应用使用临时签名。首次打开时如被 Gatekeeper 拦截，请在 Finder 中右键打开，或自行使用 Developer ID 重新签名并公证。
