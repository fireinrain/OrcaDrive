# OrcaDrive — macOS 原生 Swift 移植蓝图

> **不实现声明（2026-12-17）**：本项目不实现 macFUSE。唯一文件系统后端是 Apple File Provider。
> 本文中与 macFUSE 有关的内容仅作为历史设计记录保留。决策见 `docs/decisions/ADR-006-不实现macFUSE.md`。

> 工作名称：`OrcaDrive`。最终产品名、Bundle ID、Team ID 和图标尚待项目所有者确认。
>
> 文档版本：1.0 · 日期：2026-12-16 · 状态：设计基线，尚未实现或在真实 Mac 上验证。

这是将 [dimzfrantic/Tele2Drive](https://github.com/dimzfrantic/Tele2Drive) 的产品思路移植为 **原生 macOS Swift 应用** 的工程设计包。它不是 Wails 3 项目，也不是已编译可运行的 Xcode 工程。全包包含 22 份专题设计文档、AGENTS.md、任务 Backlog、ADR、Swift 接口草案、AI 启动提示词和资料来源。

## 一句话目标

让用户通过 macOS Finder 浏览、上传、下载和管理 Telegram 私有频道中的文件；桌面管理界面使用 SwiftUI/AppKit；Telegram 协议接入通过 TDLib/TDLibKit；优先使用 Apple File Provider 提供云文件体验，并把 macFUSE 作为可选的 POSIX 挂载后端。

## 先看这几份

1. [`AGENTS.md`](AGENTS.md)：AI 编程代理必须遵循的工程规则。
2. [`docs/00-项目范围与核心决策.md`](docs/00-项目范围与核心决策.md)：项目边界、成功标准和非目标。
3. [`docs/02-总体架构.md`](docs/02-总体架构.md)：进程边界、模块职责和数据流。
4. [`docs/04-TDLib与Telegram接入.md`](docs/04-TDLib与Telegram接入.md)：TDLibKit、会话管理、上传和下载。
5. [`docs/05-Tele2Drive兼容协议.md`](docs/05-Tele2Drive兼容协议.md)：旧频道、索引、加密和迁移兼容。
6. [`docs/06-File-Provider实现.md`](docs/06-File-Provider实现.md)：Finder 云文件扩展的主路线。
7. [`docs/07-macFUSE可选后端.md`](docs/07-macFUSE可选后端.md)：真正 `/Volumes/...` 挂载的备选路线。
8. [`docs/14-开发路线与验收清单.md`](docs/14-开发路线与验收清单.md)：按阶段拆解的可执行任务。
9. [`docs/16-风险与技术验证清单.md`](docs/16-风险与技术验证清单.md)：开工前必须验证的高风险项。
10. [`TASKS.md`](TASKS.md)：可直接拆成 GitHub Issues 的开发任务。
11. [`blueprints/Swift-Contracts.swift`](blueprints/Swift-Contracts.swift)：领域模型和模块接口草案（非完整应用）。
12. [`prompts/AI-开发启动提示词.md`](prompts/AI-开发启动提示词.md)：交给 AI 编程代理的首轮任务说明。

## 文档目录

| 文件 | 内容 |
|---|---|
| `AGENTS.md` | AI 代理总规则、开发命令、代码质量门禁 |
| `docs/00-项目范围与核心决策.md` | 范围、目标用户、成功标准、术语 |
| `docs/01-产品需求说明书.md` | 功能需求、用户流程、非功能要求 |
| `docs/02-总体架构.md` | 进程架构、模块边界、目录结构、数据流 |
| `docs/03-技术选型与ADR.md` | Swift、TDLibKit、File Provider、SQLite、依赖策略 |
| `docs/04-TDLib与Telegram接入.md` | 登录、频道、文件 API、TDLib 单实例约束 |
| `docs/05-Tele2Drive兼容协议.md` | 旧数据发现、索引兼容、加密兼容、迁移 |
| `docs/06-File-Provider实现.md` | replicated extension、同步锚点、局部读取、上传 |
| `docs/07-macFUSE可选后端.md` | `/Volumes` 挂载、文件操作语义、安装约束 |
| `docs/08-传输引擎设计.md` | 流式上传、分片、重试、断点恢复、限流 |
| `docs/09-索引数据库与同步.md` | SQLite schema、revision、三方合并、冲突 |
| `docs/10-加密与安全设计.md` | 旧算法兼容、新格式、Keychain、威胁模型 |
| `docs/11-缓存与离线策略.md` | 缓存层级、配额、离线与一致性 |
| `docs/12-原生UI与交互说明.md` | SwiftUI 页面、菜单栏、状态模型 |
| `docs/13-测试策略与质量门禁.md` | 单测、集成、文件系统、故障注入 |
| `docs/14-开发路线与验收清单.md` | Phase 0–8、任务列表、完成定义 |
| `docs/15-构建签名与发布.md` | Intel/Apple Silicon、签名、公证、更新 |
| `docs/16-风险与技术验证清单.md` | 风险分级、Spike、回退方案 |
| `docs/17-模块接口契约.md` | Swift 协议、领域模型、错误模型 |
| `docs/18-运维诊断与用户支持.md` | 日志、诊断包、恢复和数据安全 |
| `docs/19-许可证与合规检查.md` | 原项目许可、第三方依赖、Telegram 合规 |
| `docs/20-开发环境与工程初始化.md` | Xcode targets、SPM、环境矩阵、构建命令 |
| `docs/21-数据协议与故障恢复详解.md` | 数据实体、远端事务、range 映射和故障恢复 |
| `TASKS.md` | 8 个 Epic 的开发 Backlog 和 Definition of Done |
| `decisions/ADR-*.md` | 4 份已记录的架构决策 |
| `blueprints/Swift-Contracts.swift` | 初始协议与领域模型草案，不是完整可编译应用 |
| `prompts/AI-开发启动提示词.md` | 将任务交给 AI 工程代理的首轮提示词 |
| `references/技术资料与来源.md` | Apple、Telegram、TDLib、依赖和许可证资料入口 |
| `ORCA-PROTOCOL.md` | **当前协议规格**（自有协议，与 Tele2Drive 不兼容） |
| `UX-PRINCIPLES.md` | 交互反馈与错误提示原则 |
| `PRIVACY.md` | 数据清单与隐私说明 |
| `USER-GUIDE.md` | 用户指南草稿 |
| `DEPENDENCIES.md` | 依赖清单 / SBOM |
| `CONTRIBUTING.md` / `SECURITY.md` | 贡献流程和安全规则 |
| `THIRD_PARTY_NOTICES.template.md` | 发布前第三方依赖声明模板 |

## 核心技术决策

- 应用：SwiftUI + AppKit，原生 macOS App。
- 并发：Swift Concurrency；跨进程边界不传递非 `Sendable` 对象。
- Telegram：优先评估 TDLibKit（Swift Wrapper + TDLib C++）；不得自行实现 MTProto。
- 文件入口：macOS 12.3+ 的 `NSFileProviderReplicatedExtension`，并在 SDK 确认后采用 `NSFileProviderPartialContentFetching`。
- 数据库：SQLite，建议 GRDB；共享数据放 App Group 容器。
- 文件加密：兼容层按旧格式读取；新写入采用版本化、带认证的分块 AEAD。
- 可选直挂载：macFUSE 5.x；与 File Provider 分离为第二阶段。
- 最低系统版本暂定 macOS 12.3；必须通过实际 Xcode SDK、File Provider Extension target 和 Intel 设备验证后锁定。

## 重要：本项目不是“无限容量保证”

Telegram 是消息与文件平台，不是承诺无限容量、零成本或长期备份 SLA 的对象存储。应用必须遵守 Telegram 账号/套餐限制、API 限流、单文件限制、反滥用规则和数据可用性变化。对重要数据必须提示用户保留独立备份。

## 状态与边界

本包提供设计、接口草案、测试要求和 AI 开发规范。尚未完成：

- 未创建 Xcode 工程或 File Provider Extension target。
- 未编译 TDLibKit，也未验证它在指定 Xcode / macOS SDK / Intel x86_64 上可用。
- 未对真实 Telegram 账号执行登录、上传、下载或频道迁移。
- 未做旧版 `cifra.js` / `index-store.js` 的逐字段源代码审计；因此加密参数和完整 JSON schema 仍是待验证项。
- 未对原项目许可证作法律意见；公开发布移植版前必须取得明确许可或完成独立实现与合规审查。

## 交付边界

- 这是设计与实施蓝图，不含可直接运行的完整 Xcode 工程。
- `Swift-Contracts.swift` 是接口草案，不能当作已通过编译的产品源码。
- TDLibKit 的二进制架构、generated upload API、File Provider partial fetch、Extension/XPC 进程边界都是明确列出的 Spike，不做未经验证的保证。
- 旧 `index-store.js` 与 `cifra.js` 的逐行审计尚未完成；兼容字段和密码参数必须先提取真实 fixture。
- 原 Tele2Drive 许可证对修改版本再分发的授权不清晰；公开发布前需书面许可或独立实现/法律审查。

## 快速开始

1. 阅读 `AGENTS.md` 和 `docs/16-风险与技术验证清单.md`。
2. 建立只用于测试的 Telegram 账号/频道和少量无价值文件。
3. 先做 Phase 0 技术验证：TDLibKit Intel 架构、File Provider extension、XPC/IPC、partial content、TDLib generated upload。
4. 验证前不要实现完整 UI，也不要把唯一副本上传到本产品。

