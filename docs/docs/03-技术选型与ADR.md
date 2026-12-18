# 03 — 技术选型与架构决策

> **不实现声明（2026-12-17）**：本项目不实现 macFUSE。唯一文件系统后端是 Apple File Provider。
> 本文中与 macFUSE 有关的内容仅作为历史设计记录保留。决策见 `docs/decisions/ADR-006-不实现macFUSE.md`。

## 1. 选型总表

| 层 | 首选 | 备选 | 说明 |
|---|---|---|---|
| UI | SwiftUI + AppKit | AppKit only | 原生菜单栏、窗口和文件交互 |
| 并发 | Swift Concurrency | Dispatch + actor bridge | 优先 async/await 和 actor isolation |
| Telegram | TDLibKit | 直接封装 TDLib JSON/C++ API | TDLibKit 是 community Swift wrapper，TDLib 底层为 C++ |
| File Provider | NSFileProviderReplicatedExtension | macFUSE | 主路线；系统管理本地 replica |
| 直挂载 | macFUSE.framework | 不提供 | 第二阶段；需外部安装组件 |
| DB | SQLite + GRDB | SQLite3 C API | GRDB 维护活跃，仍需版本锁定和审计 |
| 加密 | CryptoKit + CommonCrypto + audited KDF | libsodium/Sodium wrapper | Legacy CTR 兼容和新 AEAD 分开 |
| 日志 | OSLog | 自有文件 logger | 敏感字段脱敏 |
| 配置 | Codable + App Group | SQLite config table | 凭据不放普通配置 |
| 构建 | Xcode + SPM | Tuist | 首版先用标准 Xcode 工程 |

## 2. SwiftUI + AppKit，而不是 Wails

该产品是 macOS 单平台产品，核心难点是 Apple File Provider、Keychain、App Group、系统扩展、Finder 和登录项。原生 Swift 可直接使用这些框架，也避免维护 Go/Web UI 与原生文件系统桥接两套生命周期。

主 UI 使用 SwiftUI；遇到状态栏、窗口行为、菜单、File Provider domain 管理、NSWorkspace 等接口时用 AppKit/Foundation。不要为“纯 Swift”而拒绝必要系统 Framework。

## 3. TDLibKit 作为 Telegram 客户端层

TDLibKit 提供 Swift 类型化接口，支持 macOS；底层依赖预构建 TDLibFramework，README 提示 SPM 下载约 300MB 级别归档。它的优点是免去自行维护 MTProto，代价是较大的二进制依赖和对 TDLib 版本的跟随。

工程决策：

- 首个 Spike 使用 TDLibKit；固定确切 tag/commit，不依赖未固定的 `main`。
- 构建时用 `lipo -info` / `file` 检查 TDLibFramework 是否包含 `x86_64` 和 `arm64`。
- 检查最低 macOS deployment target 和 Xcode SDK 兼容性。
- 检查 TDLibKit 是否暴露 `inputFileGenerated`、`writeGeneratedFilePart`、`downloadFile(offset:limit:)` 等 API；缺少时评估 fork/生成 API，不允许直接转向自写 MTProto。
- 对 TDLibKit 本身和 TDLib 二进制分别记录许可证、来源、版本和 checksum。
- TDLibKit 当前 README 强调一个 `TDLibClientManager`，且 `td_receive` 单线程接收；必须按单一所有者架构设计。

## 4. File Provider 主路线

选 `NSFileProviderReplicatedExtension`，而非 macOS legacy `NSFileProviderExtension`。Apple 文档明确指出 macOS 应实现 replicated extension，而不是使用旧的 `NSFileProviderExtension` 类。

- Replicated File Provider 在 macOS 11+ 可用。
- `NSFileProviderPartialContentFetching` 用于部分内容请求，文档列出该能力；技术资料显示该协议为 macOS 12.3+，因此产品最低版本暂定 12.3。
- 系统负责本地 replica 的 materialized/dataless 状态；应用仍负责远端同步、revision 与 operation correctness。
- 系统不保证所有应用都会请求 partial range。若应用通过 file coordination 或 clone 全文件，系统可能要求完整文件。

## 5. macFUSE 是可选后端

macFUSE framework 提供 Swift/Objective-C 面向对象的用户态文件系统接口；当前 5.5.0 宣称 macOS 12+、Intel 和 Apple Silicon。macOS 26 的 FSKit backend 不适用于目标 Sonoma 14.8.9，Sonoma 上使用的安装/内核扩展路径必须单独验证。

只有用户明确需要 `/Volumes/OrcaDrive`、POSIX 文件系统行为或 File Provider 无法满足的随机写入需求，才投入 macFUSE 后端。

## 6. SQLite + GRDB

SQLite 用作本地索引副本、operation journal、sync event log 和 cache metadata。GRDB 可提供 migration、transaction、record、observation 能力。选择前确认 Swift/Xcode 版本和 macOS 目标兼容并固定版本。

数据库不是远端 index JSON 的替代格式；二者通过双向 codec/serializer 进行同步。

## 7. 加密选型

- 新格式采用版本化分块 AES-GCM（CryptoKit）。
- 旧格式解密需兼容 AES-256-CTR 与 scrypt + AES-GCM key wrapping。CryptoKit 不提供 AES-CTR 高层 API，macOS 可通过 CommonCrypto CTR API 或审计过的实现兼容。必须使用真实旧样本和测试向量。
- 新密码 KDF 不能使用纯 HKDF 直接处理用户密码。应使用受审查的 password KDF（如 Argon2id 通过维护良好的系统/库绑定，或经性能校准的 PBKDF2-HMAC-SHA256）；记录参数、salt、版本。
- 新文件格式必须有认证标签和 AAD；不得用裸 CTR 写新文件。

## 8. 暂不选择的方案

### 自行实现 MTProto

成本高、协议复杂且安全责任大，无明显产品收益。禁止作为正常开发路线。

### rclone + 本地 WebDAV

可以做 POSIX 适配层的实验，但它将增加一个本地 HTTP 服务、token 生命周期、进程管理和缓存语义，不是原生 File Provider 路线的必要依赖。

### 只用 macFUSE

更接近 Windows 虚拟磁盘体验，但安装授权和扩展兼容成本更高；Finder 云文档系统集成度不如 File Provider。

### 只用 File Provider 作为严格 POSIX 文件系统

不应该。File Provider 提供的是系统管理的云文件域，不等同一个任意块设备或完整 POSIX FS；高频随机写、mmap、数据库等都不应作为支持目标。

## 9. ADR 索引

- `decisions/ADR-001-原生Swift而非Wails.md`
- `decisions/ADR-002-FileProvider作为主文件入口.md`
- `decisions/ADR-003-TDLibKit与TelegramAgent.md`
- `decisions/ADR-004-旧索引兼容与新加密格式.md`

