# 05 — Tele2Drive 旧协议兼容与迁移

> **不适用（2026-12-17）**：本项目已按 ADR-007 改为自有协议，与 Tele2Drive 不兼容。
> 本文保留为历史设计记录；当前协议见 `../ORCA-PROTOCOL.md`。

## 1. 兼容目标

第一阶段目标是让原 Tele2Drive 已有数据可发现、可读取、可校验；然后逐步支持用新客户端写入。不要在第一次启动时自动升级 index 格式或删除旧数据。

原项目 README / PROJECT-NOTES 对外确认的关键兼容点：

- 根私有频道通常名为 `Tele2Drive`。
- 频道识别标记 `#teledisco-v1`，不要随意修改；旧项目 notes 特别指出改 marker 会导致建立第二个频道。
- legacy index JSON 中 `app` 字段保留 `xerife-teledisco`，不要因新产品更名而改写。
- 本地原索引路径为 `dados/indice.json`，远端频道 pinned message 有一份索引。
- 文件用 Telegram document messages 表示；较大文件拆成多个 message parts。
- 目录与私有频道存在双向映射关系。
- 旧加密为每文件 AES-256-CTR，master key 由 scrypt + AES-256-GCM 包装。

## 2. 重要限制：本说明书不伪造旧 JSON schema

目前仅从公开 README/PROJECT-NOTES 核验了上述行为和标识，并没有完成对旧 `src/index-store.js`、`src/telegram.js`、`src/cifra.js` 的逐行源代码审计。因此本文件不虚构 JSON key 列表、scrypt 参数、CTR nonce/counter layout 或 message caption 结构。

开工前要将旧仓库源码检出到隔离的 `research/Tele2Drive` 目录，审计并建立：

- `legacy-index.schema.json`（基于真实 parser/writer 生成）。
- 至少 3 份脱敏测试 fixture：空盘、含文件和目录、多个 part + encrypted item。
- `legacy-crypto-vectors.json`（密文、nonce、salt、derived key metadata、明文 hash；不得包含真实用户密钥）。
- 旧频道 message sample（仅测试账号和无价值文件）。

## 3. 兼容层结构

```text
LegacyCompatibility/
├── LegacyIndexDecoder.swift
├── LegacyIndexEncoder.swift
├── LegacyIndexNormalizer.swift
├── LegacyChannelDiscovery.swift
├── LegacyMessageLocator.swift
├── LegacyPartManifest.swift
├── LegacyCryptoReader.swift
└── Fixtures/
```

### Decoder

- 宽松读取历史 JSON（允许字段缺省、旧版本字段类型差异）。
- 保存未知字段为 raw JSON value，避免升级后回写丢失。
- 将旧结构转换成内部领域模型 `DriveItem` / `RemotePart`。
- 识别 app marker/version/channel marker。
- 对非法/未知版本只读，提示用户，不做自动修复。

### Encoder

- 初期只用于兼容性 round-trip 测试和旧格式提交。
- 尽量保持字段顺序、编码和必要字段一致（除非协议说明明确允许变化）。
- 对未知字段原样保留。
- 写入之前先做 schema validation 和本地备份。

### Normalizer

将多个历史字段形式转换为统一模型；保存 `legacyRawJSON` 或 opaque extension fields，确保后续可以无损写回。

## 4. Channel discovery

不允许只按 channel title 发现。建议按顺序：

1. 使用 TDLib 获取用户 chat list。
2. 找出候选私有 channel。
3. 检查频道 description/消息中 marker `#teledisco-v1`（具体旧版存放位置需审计源码）。
4. 读取 pinned index message。
5. 检验 `app` 字段和结构。
6. 记录 Telegram peer identity + pinned message id + index revision。
7. 若候选重复，停止自动修改，提示用户选择。

## 5. 文件与 part 映射

业务模型应支持逻辑文件由一个或多个 Telegram message 表示：

```text
DriveItem (logical file, stable UUID)
  ├── RemotePart #0 -> Telegram peer + message ID + part offset/size
  ├── RemotePart #1 -> Telegram peer + message ID + part offset/size
  └── RemotePart #n -> ...
```

原 README 提到单个 part 约 1.9GB 以下，整个逻辑文件分片；具体限制必须以当前 Telegram 账号可用能力、TDLib 实际上传行为和原代码策略验证。不要把 README 中旧限额硬编码为永久常量。

必须校验：

- 每个 part size > 0（允许空文件的特殊 representation）。
- partIndex 连续或明确的排序定义。
- logicalOffset 无重叠、无空洞（除协议显式定义）。
- 所有 part total size 等于逻辑文件 size。
- filename/MIME/attributes 与逻辑 Item 元数据匹配。
- 同一个 message locator 不被两个逻辑文件意外共享。

## 6. 文件夹映射

README 描述 folders = private channels，且手机创建的私有频道可能同步成目录。需要源码确认映射算法和根目录关系。

新端内部应分离：

- `DriveDirectoryID`：客户端稳定 UUID。
- `TelegramPeerIdentity`：对应频道的远端身份。
- `displayName`：Finder 显示名。
- `remoteTitle`：Telegram channel title。
- `mappingRole`：root / directory / import-source。

目录重命名与 Telegram channel title 更新是两个可失败的操作；不能将“远端改名失败”变成“本地目录丢失”。

## 7. Legacy encryption compatibility

旧 README 确认：
- 每个文件用随机 master/file key 的 AES-256-CTR 内容加密。
- 索引存放由用户密码包装的 master key。
- key wrapping 使用 scrypt + AES-256-GCM。
- Windows 使用 DPAPI 保护本地配置副本。

macOS 需要从旧代码提取以下精确内容：

1. scrypt N/r/p、输出长度和 salt 长度。
2. GCM nonce、tag、AAD、ciphertext 包装格式。
3. file key 长度和生成方式。
4. CTR IV/nonce/counter 初始值、counter endian、是否允许随机 offset。
5. 加密后的文件是否有 header、padding、明文大小字段。
6. 文件名是否随机化，原名存在哪里。
7. 加密开关开启前的旧文件如何标识。

兼容策略：

- 旧文件只读解密先实现；旧格式写入暂缓。
- 用已知测试 fixture 做 byte-for-byte 解密验证。
- 对每个 legacy 文件在解密后计算 SHA-256 与原始 hash fixture 对照。
- 若缺少 nonce/key/格式信息，不尝试猜测，提示该文件无法识别并保留密文。
- DPAPI 不可迁移到 macOS；只迁移用户密码包裹 key 数据，重新在 macOS Keychain 建立本机密钥保护。

## 8. TDLib session 不兼容

GramJS session 与 TDLib database/session 格式不同。不得尝试直接复用或改写旧 session。用户在新应用中通过 TDLib 重新授权。原 Telegram 文件不会因为重新登录 TDLib 而改变；但是本地旧配置、`api_hash` 和 Windows DPAPI 数据不能直接迁移。

## 9. 迁移模式

### Read-only compatibility mode

- 发现旧 channel marker 和 index。
- 下载/读取/解密文件。
- 不修改远端 index、不删除、不改名。
- 用于最先交付和真实数据兼容测试。

### Dual-write transition mode

- 旧 JSON schema 保持远端格式。
- SQLite 是本地 projection。
- 所有用户变更同时写入操作日志与旧 index codec。
- 未经过备份与冲突检查不改 schema。

### New protocol mode

未来才考虑新 index schema。只有当旧端兼容路线退出、提供 migration tool、两端都有备份且多端用户明确升级后，才可切换。

## 10. 不变量

- marker 不变。
- legacy `app` marker 保留。
- 所有远端 file message 都能被 index locator 找到。
- 没有完整上传确认的 part 不进入 committed index。
- 删除优先 tombstone。
- unknown field preservation 必须有测试。
- 任意 index migration 可回滚到上一份完整 JSON。

