# 旧项目源码审计记录（Tele2Drive-main，2026-12-17）

> 源码位置：`docs/Tele2Drive-main`（用户提供的原项目副本）。
> 本记录只包含从源码逐行确认的事实；未确认的字段明确标注。
> 真实用户数据 fixture 仍未提供，因此兼容性还只对"源码定义的格式"负责。

## 1. 已确认的常量

| 常量 | 值 | 来源 |
|---|---|---|
| 频道标记 | `#teledisco-v1` | `src/telegram.js:16` |
| 远端索引文件名 | `teledisco-indice.json` | `src/telegram.js:17` |
| 下载请求块大小 | 1 MiB | `src/telegram.js:18` |
| 上传分块 | 512 KiB | `src/telegram.js:20` |
| "大文件"上传阈值 | 10 MiB（超过用 `SaveBigFilePart`/`InputFileBig`） | `src/telegram.js:21` |
| 单个 Telegram part 上限 | 1900 MiB | `src/webdav.js:10` |
| 索引 `app` 字段 | `xerife-teledisco` | `src/index-store.js:62` |
| 索引 `version` | `1` | `src/index-store.js:62` |

## 2. 频道发现

`src/telegram.js:166-197`：

- 保存过的 `{id, hash}` 先尝试复用，失败则重新搜索。
- 在最近 500 个 dialogs 中找 `creator` 且标题等于 `Tele2Drive` 的 channel。
- 然后用 `channels.GetFullChannel` 检查 `fullChat.about` 是否包含 `#teledisco-v1`。
- 找不到时创建 broadcast channel，about 为
  `Tele2Drive storage. Do not delete the messages here. #teledisco-v1`。
- **标题不是可靠主键**；marker 在频道 about 里。

## 3. 索引 JSON schema（源码定义）

`src/index-store.js:50-63`：

```json
{
  "app": "xerife-teledisco",
  "version": 1,
  "rev": 0,
  "savedAt": 0,
  "nodes": [
    {"path": "/", "type": "dir", "mtime": 0, "ctime": 0},
    {"path": "/a/b.txt", "type": "file", "size": 0, "parts": [], "mtime": 0, "ctime": 0}
  ],
  "meta": {}
}
```

- `nodes` 是扁平数组，`path` 是归一化后的 POSIX 路径（保留原始大小写）。
- 节点主键是 `path.toLowerCase()`（Windows 语义，`src/index-store.js:17`）。
- `type` 只有 `dir` / `file`。
- 文件节点：`size`、`parts`、`mtime`、`ctime`。
- 目录节点：`mtime`、`ctime`。
- `meta` 是开放字典，已确认的子键：
  - `meta.cifra`：密钥信封（见 §5），`src/engine.js:128-187`；
  - `meta.tombstones`：`{"/小写路径": 时间戳}`，`src/index-store.js:65-84`；
  - `meta.sync`：`{chats: {key: {key,title,kind,ref,on,at}}, ultimo}`，`src/engine.js:436-511`；
  - `meta.pastas`：文件夹 → 频道引用映射，`src/engine.js:449, 547-549`。
  - 其他未知子键必须原样保留。

### 路径归一化（`src/index-store.js:7-19`）

```text
norm(p): 反斜杠→'/'；丢弃空段与'.'；'..' 弹出上一段；结果加前导'/'
keyOf(p): norm(p).toLowerCase()
```

## 4. part locator（索引 → Telegram 消息）

`src/index-store.js:20-21`：

```text
tagParte(pt) =
  pt.chat ? (chat.type == 'self' ? 'self'
             : (chat.type == 'channel' ? 'c'
                : chat.type == 'chat' ? 'g' : 'u') + chat.id)
           + ':' + pt.msgId
  : 'tdc:' + pt.msgId
```

- 没有 `chat` 的 part 位于根频道（`tdc`）。
- part 对象还可能包含：
  - `cx`：该 part 内容的 AES-CTR IV（base64，16 字节），`src/telegram.js:311, 320-322`；
  - `thumb`：缩略图信息（结构未在本次审计中确认，按未知字段保留）。

## 5. 加密参数（`src/cifra.js`）

### 5.1 主密钥与包装（`cifra.js:10-40`）

| 参数 | 值 |
|---|---|
| 主密钥 | 32 字节随机 |
| KDF | scrypt，密码先 `normalize('NFC')` |
| scrypt `N` | `1 << 15` = 32768 |
| scrypt `r` | 8 |
| scrypt `p` | 1 |
| scrypt `maxmem` | 64 MiB |
| salt | 16 字节随机 |
| 派生长度 | 32 字节 |
| 包装算法 | AES-256-GCM，12 字节随机 IV，16 字节 tag |
| 密码最短长度 | 6 字符 |

信封字段（`cifra.js:30`）：

```json
{"v":1, "id":"<16 hex>", "sal":"<base64>", "iv":"<base64>",
 "chave":"<base64 密文>", "tag":"<base64>", "at": 0}
```

`id = sha256("teledisco-id" || masterKey).hex.slice(0, 16)`（`cifra.js:17`）。

### 5.2 文件内容（`cifra.js:42-62`）

- AES-256-CTR，每个 part 一个随机 16 字节 IV。
- counter 初值 = 128-bit 大端整数 `iv + floor(offset/16)`（mod 2^128）。
- 任意 offset 读取：从 counter 开始，先跳过 `offset % 16` 字节，再解密。
- 新文件：随机 IV，流式加密，IV 以 base64 存进索引的 `cx`。

### 5.3 已生成的权威测试向量（由原版 Node 代码产生）

CTR（key=`000102...1f`，IV base64=`8O/u7ezr6uno5+bl5OPi4Q==`，明文=`00 01 02 ...`）：

```text
offset 0  -> 0af1cb0590c383a36e6fff720ac588db361680d2
offset 5  -> c383a36e6fff720ac588db361680d2da0feba71f
offset 15 -> db361680d2da0feba71f6ff6423f1faeacdf9692
offset 16 -> 361680d2da0feba71f6ff6423f1faeacdf969209
offset 17 -> 1680d2da0feba71f6ff6423f1faeacdf96920904
offset 31 -> acdf9692090468ddf70c7d4f72e31710d29e70f3
offset 32 -> df9692090468ddf70c7d4f72e31710d29e70f33f
offset 33 -> 9692090468ddf70c7d4f72e31710d29e70f33f03
offset 63 -> 3fbe06c9ec78738043e9ec2424174e454c4c6896
offset 64 -> be06c9ec78738043e9ec2424174e454c4c68963a
offset 80 -> 4c68963a6f24d8e7bd43170ab3e3f9bf10226791
```

scrypt（password=`test-pass`，salt=`00112233445566778899aabbccddeeff`，N=32768，r=8，p=1）：

```text
3d4ff5220a45d7caaad7280d3f4aaee63a539b22e960486db5af9209d626fcaf
```

`idChave(key)`（同上 key）：`846b79a54d240e26`。

## 6. 远端索引发布

`src/telegram.js:620-652`：

- 索引 JSON 作为 document（文件名 `teledisco-indice.json`）上传到根频道。
- caption：`#teledisco-v1 index rev <rev>`。
- 随后 `messages.UpdatePinnedMessage(silent: true)` 置顶该消息。
- 读取时先看频道最近 30 条消息，按文件名匹配，取最大 message id；必要时用搜索；比已知 id 旧则跳过下载。

## 7. 仍缺失

- 真实用户旧索引 / 频道样本（只对源码格式负责，尚未对真实数据负责）。
- `thumb` 字段结构。
- `meta.pastas`、`meta.sync.chats` 的完整字段语义（目前只确认引用结构）。
- 原项目许可证对再分发的授权边界（`LICENCA.txt` 权威，见 docs/19）。
