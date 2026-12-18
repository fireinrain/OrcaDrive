# 依赖清单（Dependency Inventory / SBOM）

> 对应 `TASKS.md` TDN-005。版本以仓库中的 `Package.resolved` 为准；发布前必须重新审计。
> 发布用的第三方声明模板见 `THIRD_PARTY_NOTICES.template.md`。

## 当前依赖（2026-12-17）

| 组件 | 固定版本 / 修订 | 来源 | 许可证 | 二进制 | 架构 | 最低系统 | 维护状态 | 替代方案 |
|---|---|---|---|---|---|---|---|---|
| Domain（本项目） | 本地包 `Packages/Domain` | 本仓库 | 待定（项目自身） | 否 | 源码 | macOS 12 | 自维护 | — |
| TDLibKit | `1.5.2-tdlib-1.8.71-f10611ee`，commit `8654ff603ad156047b2758ac2e2701687c6b2130` | https://github.com/Swiftgram/TDLibKit | MIT（checkout 中 LICENSE 已核对） | Swift 源码 | 源码 | macOS 10.15（manifest） | 社区维护，活跃度需持续观察 | 直接封装 TDLib JSON/C++ API |
| TDLibFramework | `1.8.71-f10611ee`，commit `83b6df6d95320ca42acb1898d67d1c7a6d1c4182` | https://github.com/Swiftgram/TDLibFramework | 包装层 MIT；内含 TDLib 二进制按 TDLib 自身的 Boost 1.0 许可审查 | 是（静态归档，macOS slice 约 196 MB） | `x86_64` + `arm64`（`lipo -info` 已验证） | 未声明；对象文件按 macOS 15.0 构建（链接告警） | 社区维护 | 自行从 TDLib 源码构建 universal framework |
| TDLib | 1.8.71-f10611ee（随 TDLibFramework） | https://github.com/tdlib/td | Boost Software License 1.0（以实际版本 license 文件为准） | 是 | 同上 | 同上 | Telegram 官方维护 | — |
| Swift 标准库 / Foundation / SwiftUI / AppKit / FileProvider / Security / CommonCrypto / CryptoKit / SQLite3 | Xcode 16.2 工具链与 macOS SDK 15.2 | Apple | Apple SDK 条款 | 系统 | 系统 | 见 deployment target | Apple | — |

## 二进制校验

TDLibFramework macOS 二进制（`macos-arm64_x86_64/TDLibFramework.framework/Versions/A/TDLibFramework`）：

```text
SHA-256: 7ba637ead3ee0e3112817c3c8475abe903f836dc4db728900db1220098940afd
lipo:    x86_64 arm64
size:    ~196 MB (static archive)
```

## 已知兼容性风险

- TDLibFramework 的目标文件按 macOS 15.0 构建；链接到较低 deployment target 时出现
  `was built for newer 'macOS' version (15.0) than being linked (12.0)` 告警。
  Sonoma 14.8.9 实机可运行；macOS 12.3 未验证（见 `verification/2026-12-17-phase0-tdlibkit.md`）。
- TDLibKit 的 `DTO.make(with:)` 不设置 snake_case encoder；本工程在 `TelegramRuntime` 中显式注入。升级时必须复验。

## 未引入

- GRDB（当前使用系统 SQLite3；若引入需固定版本并审计）。
- macFUSE：**不实现**（ADR-006，仅使用 File Provider）。
