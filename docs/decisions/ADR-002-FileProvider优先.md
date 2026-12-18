# ADR-002：Apple File Provider 作为第一版文件系统入口

> **不实现声明（2026-12-17）**：本项目不实现 macFUSE。唯一文件系统后端是 Apple File Provider。
> 本文中与 macFUSE 有关的内容仅作为历史设计记录保留。决策见 `decisions/ADR-006-不实现macFUSE.md`。

- 状态：Accepted（主路线）
- 日期：2026-12-16

## 背景

产品主要目标是把远端 Telegram 文件呈现为 Finder 可浏览的云文件；系统可管理文件物化、驱逐和文件协调。File Provider 比自建 FUSE 文件系统更贴近云盘模型。

## 决策

第一版使用 `NSFileProviderReplicatedExtension`。目标最低系统版本暂定 macOS 12.3，以 partial content 能力为考虑；最终必须按实际 SDK availability 复核。

## 后果

优点：Finder/系统集成、云文件占位符和系统管理物化。缺点：扩展生命周期受系统管理；部分读取取决于调用路径；不能保证零本地缓存或所有应用均使用 range fetch。

## 替代

用户明确要求 `/Volumes/OrcaDrive` 和 POSIX 语义时，单独实现 macFUSE adapter，不把 FUSE callback 混入 Provider 实现。
