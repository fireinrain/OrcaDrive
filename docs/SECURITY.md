# Security Policy

## 安全目标

保护 Telegram 授权凭据、TDLib database、文件加密密钥、文件内容和本地索引，避免日志泄漏和错误远端删除。

## 报告安全问题

在项目建立正式私密安全联系方式之前，不要将漏洞报告、日志或真实账号数据公开在 issue。报告中仅提供可复现步骤和脱敏环境信息。

## 敏感信息处理

- `api_hash`、验证码、2FA 密码、TDLib database key、文件密钥必须放入 Keychain 或安全输入路径。
- 禁止写入源码、`.env`、UserDefaults、崩溃日志或普通 SQLite 字段。
- 诊断包导出前必须脱敏；用户明确同意前不得自动上传诊断包。
- 真实文件和 Telegram 消息不得进入仓库 fixture。

## 加密要求

- 新加密格式使用成熟 AEAD 实现，不自制密码学原语。
- 每个 key 下 nonce 不可重复；密钥轮换、格式版本和恢复方式必须文档化。
- Legacy AES-CTR 没有认证标签的风险必须清楚说明；认证失败或 hash 不一致时不向上层返回可用文件。

## 数据保护

- 默认不永久删除远端消息；先 tombstone，给出可恢复窗口。
- 远端写入必须具备 operation journal 和 reconciliation。
- 不把 Telegram 当作唯一备份。
