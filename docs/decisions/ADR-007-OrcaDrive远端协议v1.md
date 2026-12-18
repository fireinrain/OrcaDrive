# ADR-007：OrcaDrive 自有的远端协议 v1（与 Tele2Drive 不兼容）

- 状态：Accepted
- 日期：2026-12-17
- 取代：ADR-004（保留旧版远端协议）

## 背景

早期阶段为了评估旧数据，我们审计并实现了 Tele2Drive 的远端格式。项目所有者随后明确：OrcaDrive 是新产品，只借鉴思路，不与 Tele2Drive 兼容。同时，旧格式存在结构性问题（单张全量 JSON、无并发合并、路径即身份、无认证加密、无操作日志）。

## 决策

1. **不兼容 Tele2Drive。** 不使用其频道标记、`app` 字段、索引 schema、part 元数据或加密格式。`docs/Tele2Drive-main` 仅作为参考资料保留，不参与构建。
2. **标识符使用 ULID**（26 字符 Crockford Base32，按时间排序），取代 UUID。
3. **远端索引 = 追加式、带版本的记录日志 + 周期快照**，由 OrcaDrive 自己定义。
4. **逻辑目录与物理频道解耦**：目录身份是 ULID，`StorageBinding` 决定内容存放在哪个 peer。
5. **所有新内容使用 v2 AEAD 加密格式**（见 ADR-005）。

## 协议 v1 的核心结构（设计目标）

```json
{
  "magic": "ORCA",
  "protocol": 1,
  "schema": 1,
  "minReader": 1,
  "device": "<ULID>",
  "deviceSeq": 1,
  "baseRevision": 0,
  "revision": 1,
  "previousHash": "<hex>",
  "payload": { "type": "..." },
  "ext": {}
}
```

规则：
- `protocol` 只在破坏性变化时增加；reader 见到更高版本必须拒绝。
- `schema` 只做增量变化；未知字段保留，未知消息类型安全跳过。
- 每条记录计算 SHA-256，形成哈希链。
- 发布前校验 `baseRevision`，发布后回读确认。

## 实施顺序

1. Domain：ULID（已完成）、协议信封与新记录类型。
2. IndexStore：新的远端索引存储与本地投影。
3. ApplicationServices：发现、导入、发布切换到新协议。
4. 删除 `Legacy*` 代码路径（旧资料文档保留）。
5. 更新所有文档与测试。

## 后果

- 与 Tele2Drive 数据不互通；旧数据只能通过一个未来可选的只读导入器处理（若需要）。
- 复杂度集中在“我们自己定义的协议”，但换来了可合并、可恢复、可升级的设计。
- 现有核心（SQLite 投影、journal、TransferEngine、v2 加密、File Provider、Agent）不受影响。
