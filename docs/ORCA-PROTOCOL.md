# OrcaDrive 远端协议 v1（规格）

> 自有协议，与 Tele2Drive/Xerife TeleDisco **不兼容**。决策见 `decisions/ADR-007-OrcaDrive远端协议v1.md`。
> 旧项目资料保留在 `Tele2Drive-main/`，仅作参考，不参与构建。

## 1. 标识符

- 所有持久标识符是 **ULID**（26 字符 Crockford Base32，按时间排序）：item、part、operation、space、device、conflict。
- 文件与目录身份是 item ULID；路径/文件名只是属性。
- Telegram 本地 file id 是临时值，绝不持久化；远端定位使用 `(peer, messageID, partIndex)`。

## 2. 存储布局

- 每个空间有一个**根频道**（私有广播频道），其描述包含：
  `OrcaDrive storage. Do not delete the messages here. #orcadrive_v1`
- 索引文档以消息形式存放在该频道：
  - 文件名：`orca-index.<12 位十进制 revision>.<device ULID>.json`
  - caption：`#orcadrive_v1_index_rev_<revision>`（可在 Telegram 中搜索）
  - 最新索引消息会被置顶。
- 文件内容按 part 存为 document 消息；part 元数据由索引记录。

## 3. 索引记录

```json
{
  "magic": "ORCA",
  "protocol": 1,
  "schema": 1,
  "minReader": 1,
  "capabilities": ["..."],
  "device": "<device ULID>",
  "deviceSeq": 2,
  "baseRevision": 1,
  "revision": 2,
  "previousHash": "<前一条 contentHash 的 base64>",
  "payload": { "type": "snapshot", "revision": 2, "items": [...], "tombstones": [...] },
  "ext": {}
}
```

规则：
- `magic` 必须为 `ORCA`。
- `protocol`：线协议版本，破坏性变化才增加；reader 遇到更高版本必须拒绝。
- `schema`：数据结构版本，只允许增量变化；未知字段保留（`ext` 与 payload 内的未知键）。
- `minReader`：最低 reader 版本；低于此版本的客户端必须拒绝。
- `capabilities`：能力协商（排序后参与哈希）。
- `baseRevision`：乐观并发基础；`revision > baseRevision`。
- `previousHash`：前一条记录的 `contentHash`，形成哈希链。
- `contentHash = SHA-256(按键排序的规范化 JSON)`。

## 4. Payload 类型

| type | 内容 |
|---|---|
| `put` | 一个 `DriveItem` |
| `remove` | `{ "itemID": "<ULID>" }` |
| `snapshot` | 完整状态：`revision`、`items`、`tombstones` |

未知 type 必须原样保留并可重新编码（前向兼容）。

## 5. 发布规则（原子性）

1. 读取当前最新记录（无则视为 revision 0）。
2. `expected != current` → 版本冲突，重新拉取后重试。
3. 候选记录必须 revision 递增且通过链校验。
4. 上传索引文档。
5. 等消息发送完成后置顶（幂等，可重试）。
6. **回读确认** revision 与内容哈希；不一致 → `operationNeedsReconciliation`。

## 6. 本地投影

- SQLite 是远端索引的物化视图：items、remote_parts、operations、sync_changes、spaces、conflicts、operation_parts、sync_base。
- 每次远端发布前先持久化 operation 和每个已确认 part；崩溃后对账。
- 删除先 tombstone，保留恢复窗口。

## 7. 加密

- 内容：v2 分块 AES-256-GCM（AAD 绑定 fileUUID、格式版本、块序号、明文长度、块大小）。
- 每文件随机 DEK；密码派生 KEK 包装 envelope（PBKDF2-HMAC-SHA256，参数版本化）。
- 明文 SHA-256 仅作本地校验元数据。
- 密钥只在 Keychain（共享 access group 供扩展使用），绝不进入索引或日志。

## 8. 版本与升级

- 只加字段、只加消息类型、只加 capability。
- 迁移前备份，失败可回滚。
- 不做隐式格式转换。
