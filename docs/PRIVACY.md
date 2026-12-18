# 隐私与数据清单

对应 `TASKS.md` TDN-802。原则：本地优先、无自建中转服务器、无默认遥测、诊断包脱敏。

## 数据存放在哪里

| 数据 | 位置 | 说明 |
|---|---|---|
| 文件正文 | Telegram 私有频道（用户自己的账号） | 用户自己的云端；应用不经过任何第三方服务器 |
| 远端索引 JSON | Telegram 根频道的 pinned document | 兼容 Tele2Drive：`app: "xerife-teledisco"` |
| 业务索引 / 操作日志 / 冲突 / 空间 | 本机 SQLite（App Group 容器 `Shared/app.sqlite`） | 路径、大小、版本、part locator |
| `api_hash`、TDLib 数据库密钥 | 系统钥匙串 | 不写配置文件、不写 SQLite |
| TDLib 会话与缓存 | TDLib 专用目录 | 由 TDLib 管理，独立于业务数据库 |
| 块缓存 | 本机缓存目录 | 可按 LRU/配额清理 |
| 加密文件密钥 | 包装后的 envelope（索引中）+ 用户密码（不保存） | 密码只存在于内存 |

## 不收集

- 无 telemetry、无崩溃上报、无使用统计。
- 不自建服务器，不代理用户流量。
- 不读取未授权范围的 Telegram 会话（导入需用户明确勾选）。

## 日志

- OSLog，subsystem `com.fireinrian.orcadrive`，固定 category。
- 不记录：`api_hash`、手机号、验证码、2FA 密码、消息正文、文件内容、密钥、原始 TDLib JSON。
- 文件/peer 标识使用不可逆短哈希（`LogRedaction`）。

## 诊断包

只包含：版本、系统/架构、schema 版本、space 数量与 revision、operation 状态计数。不包含文件名、路径、peer ID、消息、凭据或会话。

## 数据保留

- 删除先 tombstone，保留可恢复窗口；物理删除需显式流程。
- 冲突记录保留到用户解决。
- 缓存可由用户清理；清理不影响 Telegram 远端数据。

## 用户须知

- Telegram 不是唯一备份，请保留独立备份。
- 加密密码丢失不可恢复。
- 退出登录与清除本地数据是两个独立操作。
