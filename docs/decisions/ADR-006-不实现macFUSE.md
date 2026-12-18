# ADR-006：不实现 macFUSE，仅使用 File Provider

- 状态：Accepted
- 日期：2026-12-17

## 背景

设计阶段保留 macFUSE 作为可选的第二后端，用于 `/Volumes` 路径和完整 POSIX 语义（docs/07）。评估后确认它的代价很高：

- 需要用户安装第三方运行时并批准系统扩展（Apple Silicon 还需降低启动安全性）；
- 挂载需要非沙盒/特权 helper，与现有沙盒 App + Extension 架构不同；
- 读写缓存、写 staging、配额、崩溃恢复都要自行实现；
- macOS 26 起 Apple 的官方方向是 FSKit，macFUSE 属于过渡方案；
- 与 File Provider 同时写入同一 Space 需要额外的 journal/锁方案，复杂度显著上升。

## 决策

**不实现 macFUSE。** 唯一文件系统后端是 Apple File Provider
（`NSFileProviderReplicatedExtension` + partial content fetching）。

- 删除 `MacFUSEAdapter` 模块及其设置项。
- 相关设计文档保留为历史记录，并在顶部标注“不实现”。
- `TASKS.md` Epic 7 标记为不实现。

## 后果

- 用户通过 Finder 使用云盘，没有 `/Volumes/OrcaDrive` 挂载点。
- 不承诺支持任意 POSIX 随机写、`mmap`、数据库文件等场景（File Provider 本来也不适合）。
- 复杂度、安装门槛和潜在数据损失风险显著降低。
- 若未来需要 POSIX 后端，应优先评估 FSKit，并重新开启 ADR。
