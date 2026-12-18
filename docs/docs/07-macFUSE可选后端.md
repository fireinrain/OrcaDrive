# 07 — macFUSE 可选后端设计（⛔ 不实现）

> **不实现声明（2026-12-17）**：本项目不实现 macFUSE。唯一文件系统后端是 Apple File Provider。
> 本文中与 macFUSE 有关的内容仅作为历史设计记录保留。决策见 `docs/decisions/ADR-006-不实现macFUSE.md`。

## 1. 为什么保留 macFUSE

File Provider 是 Finder 云文件入口，但不等同一个任意 POSIX 文件系统。若用户需要明确的 `/Volumes/OrcaDrive` 路径、某些命令行工具需要真实挂载路径，或希望更接近原版 Windows drive 的文件系统模型，可以实现 macFUSE backend。

macFUSE 的 `macFUSE.framework` 提供 Swift / Objective-C 的面向对象用户态文件系统 API。macFUSE 5.5.0 官网列出 macOS 12+、Intel 与 Apple Silicon 支持；macOS 26 的 FSKit backend 不适用于 Sonoma 14，因此 Sonoma 上要按传统 macFUSE 安装/内核扩展路径验证。

## 2. 产品形态

```text
Finder / shell / POSIX apps
          |
          v
/Volumes/OrcaDrive
          |
          v
macFUSE callback bridge (Swift)
          |
          v
FilesystemUseCases
          |
          +--> IndexStore
          +--> TransferEngine
          +--> CryptoEngine
          +--> CacheEngine
          +--> TelegramAgent
```

## 3. 不与 File Provider 共用的东西

共用：Domain model、IndexStore、TelegramCore facade、TransferEngine、CryptoEngine、CacheEngine、SyncEngine。

不共用：File Provider enumerator、materialization callback、Provider anchor、FUSE inode/handle/attribute cache。两个适配器必须各自正确表达系统 API 的语义。

## 4. 文件系统 callback 设计

至少需要评估：

- `getattr`：返回 file attributes、size、mtime、mode。
- `readdir`：目录分页/缓存和 cookie。
- `open` / `release`：创建远程读写 handle；不能每个 POSIX read 都重建 Telegram 请求。
- `read`：offset/size → TransferEngine range fetch → decrypt → 返回 bytes。
- `write`：对高频随机写采用受控本地 staging/cache，不建议直接在 Telegram 做随机覆盖。
- `flush` / `fsync`：定义何时认为数据本地持久、何时远端提交。
- `create` / `mkdir`：建立本地 pending object。
- `unlink` / `rmdir`：tombstone 与远端清理。
- `rename`：文件/目录移动、跨 channel 行为。
- `truncate`：文件大小调整。
- `statfs`：Telegram 不提供可靠的真实剩余容量，应提供合理的虚拟值/未知值并在 UI 说明，不得伪造“无限 free space”。

具体 callback API 以当前 macFUSE 版本头文件和 demo 为准，不在本设计文档中虚构 method 签名。

## 5. 读语义

- 维护 `FileHandleState`：itemID、version、read offset、last access、open count。
- 对相邻请求做 range coalescing。
- TTL 只应用于缓存，不得让一个已打开 handle 读取到两个不同 remote versions。
- 若文件版本发生变化，旧 handle 继续读旧缓存/返回 stale error；不能把新旧 bytes 拼到一起。
- 随机读未命中缓存时按实际 Telegram chunk/part 规则取数。

## 6. 写语义

纯远端对象存储不适合 POSIX 原地随机写。推荐策略：

1. open-for-write 时创建本地 staging file 或 sparse cache file。
2. 所有 write 先落在本地 staging。
3. flush/fsync 时将完整文件或 changed range 形成一个新版本；Telegram 文件 message 是不可原地覆盖的，通常需要上传新 message，再原子切换 index locator。
4. 远端提交成功后更新 metadata revision。
5. 旧 message 根据保留策略延迟清理。
6. 失败保留 staging 和 pending op，用户可重试。

若选择 direct streaming create-only，则明确限制：不支持已有文件任意随机写；只支持新建文件顺序写和安全 close/commit。

## 7. 安装、签名和授权风险

- 需要安装 macFUSE runtime；应用本身不能假设用户机器已安装。
- Sonoma 14 使用的 macFUSE backend/系统扩展授权流程必须实机确认。
- Apple Silicon 与 Intel 的安装体验可能不同。
- macFUSE 是第三方内核/系统集成依赖，应用应检测版本、未安装状态、未授权状态、mount helper 不可用等问题。
- 不要用 `sudo` 静默执行高权限脚本；展示明确安装说明。
- 卸载/升级要安全卸载 mount，避免打开文件句柄中断导致丢写。

## 8. MVP 取舍

第一版不开发 macFUSE。先完成 File Provider；用户明确需要 `/Volumes` 后再启动 macFUSE Spike。macFUSE 可作为后续高级功能，且它与 File Provider 模式不能同时对同一操作执行远端写入，除非共享 operation journal 和冲突锁方案已经验证。

