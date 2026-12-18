# AGENTS.md — OrcaDrive 工程代理规则

> **不实现声明（2026-12-17）**：本项目不实现 macFUSE。唯一文件系统后端是 Apple File Provider。
> 文中与 macFUSE 有关的内容仅作为历史设计记录保留。决策见 `docs/decisions/ADR-006-不实现macFUSE.md`。

本文件是本仓库所有 AI 编程代理、自动化代码生成工具和协作者的强制规则。发生冲突时，优先级为：用户明确要求 > 本文件 > 对应设计文档 > 代码注释。不能为了让任务“看起来完成”而绕过数据安全、测试或兼容性要求。

## 1. 项目身份

- 项目：OrcaDrive（工作名称，最终品牌待定）。
- 平台：macOS 原生应用，Intel `x86_64` 和 Apple Silicon `arm64`。
- 语言：Swift；优先 Swift 6 语言模式和严格并发检查。若依赖暂不满足，必须在 PR 中列出明确的兼容边界，不可悄悄关闭全局检查。
- UI：SwiftUI + AppKit。
- Telegram：TDLibKit / TDLib；不要从零实现 MTProto。
- 主文件提供方式：Apple File Provider replicated extension。
- ~~可选第二后端：macFUSE~~ —— **不实现**：仅使用 File Provider（ADR-006）。
- 本地数据库：SQLite / GRDB。
- 最低系统版本设计目标：macOS 12.3；实际以 Xcode SDK、目标硬件和 File Provider API 验证结果为准。

## 2. 数据安全原则（最高优先级）

1. **绝不把 Telegram 当作唯一备份。** UI、README、日志和发布说明不得声称数据不会丢失或“真正无限”。
2. 禁止在未经确认的情况下对真实用户频道执行批量删除、清空、移动或覆盖。
3. 删除操作必须经过本地 operation journal；先创建 tombstone，再按明确策略执行远端删除。默认提供可恢复窗口。
4. 不得在上传成功、消息确认、索引提交和本地状态提交之间制造不可恢复的数据窗口。文件进入可见索引前，远端各 part 必须已被 TDLib 确认。
5. 任何远端写入都必须有幂等键或可重放识别机制；重试不得无意创建重复消息。
6. 不得覆盖已有 remote locator、message ID、文件 key 或 revision，除非处于明确的迁移事务。
7. 对未知字段采取 forward-compatible 处理：反序列化、编辑和重新写回时保留未知 JSON 字段。
8. 不得把唯一文件 key、密码、`api_hash`、TDLib auth/database key、手机号、验证码或完整 Telegram update 写入日志。
9. 测试默认使用 mock transport 和专用测试账号；破坏性集成测试必须显式启用环境变量 `ALLOW_DESTRUCTIVE_TELEGRAM_TESTS=1`。
10. 所有涉及加密格式的变化必须提供版本号、测试向量、迁移/回滚策略和安全审查说明。

## 3. 仓库与目录约定

建议的目标目录（Xcode target 名称尚待生成后对齐）：

```text
OrcaDrive/
├── App/                         # 主 SwiftUI app
├── AppCore/                     # App 生命周期、配置、协调器
├── Features/                    # Dashboard / Files / Transfers / Settings
├── Shared/                      # App 与 extension 共用的 Sendable 模型
├── Packages/
│   ├── Domain/                  # 纯业务实体和错误
│   ├── TelegramCore/             # TDLibKit adapter
│   ├── IndexStore/               # JSON compatibility + SQLite
│   ├── TransferEngine/           # 上传/下载调度、重试、分片
│   ├── CryptoEngine/             # legacy decrypt + v2 AEAD
│   ├── CacheEngine/              # block cache / quota
│   ├── SyncEngine/               # change log / merge / conflict
│   └── ApplicationServices/      # 用例编排
├── Extensions/
│   └── FileProviderExtension/    # NSFileProviderReplicatedExtension
├── XPCServices/                  # TelegramAgent（经过 Spike 后决定是否保留）
├── Tests/
└── docs/
```

禁止把整个系统写在 `AppView.swift`、`TelegramManager.swift` 或单个 `@Observable` 类中。UI 不得直接调用 TDLib API 或操作 SQLite 表。

## 4. 架构规则

### 4.1 依赖方向

- `Domain` 不依赖 SwiftUI、AppKit、FileProvider、TDLibKit、GRDB。
- `TelegramCore` 实现 `TelegramTransport`，不得向上层泄漏 TDLib 自动生成类型。
- `IndexStore` 实现 repository protocol；旧 JSON codec 与 SQLite repository 分开。
- `TransferEngine` 只依赖抽象 transport、index、crypto、cache。
- File Provider Extension 通过 Use Case / Agent facade 访问核心能力；不能直接 import UI Feature。
- UI 只通过 `AppFacade` / view model 调用用例。
- App 与 Extension 之间通过经验证的 XPC/custom service/App Group 契约通信；不能假设两个进程共享内存。

### 4.2 TDLib 生命周期

- TDLibKit README 明确指出 `td_receive` 只能由单个线程调用；每个进程只允许一个 `TDLibClientManager`，且必须按序处理 update。
- 所有 create client、send、update routing、close 都必须归属于 `TelegramRuntime`。
- 不允许在 View、ViewModel、File Provider method 或任意 Task 中 new 一个 manager。
- 退出时先停止接收新操作、完成/持久化 transfer journal、请求 TDLib close，再结束 Agent。
- `closeClients()` 的阻塞行为必须隔离在专用生命周期队列；不得阻塞主线程。
- 若主 App 和 File Provider Extension 都需要 Telegram 能力，先验证唯一 Agent/XPC 的生命周期、sandbox 与 entitlements。验证通过前不能让两个进程同时打开同一 TDLib 数据目录。

### 4.3 Swift Concurrency

- `Sendable` 是默认要求；跨 actor 只传值类型/不可变快照。
- 不得把 TDLibKit 非 Sendable class 直接跨 actor 传递。用 actor 隔离或专用 serial queue wrapper。
- 对 continuation 使用 checked continuation；确保成功、失败、取消只 resume 一次。
- 每一个长任务必须有取消路径与超时策略。
- 不得用 `Task.detached` 逃避 actor 隔离；必须说明 executor 与生命周期。
- 不可用 `DispatchSemaphore.wait()` 阻塞 Swift cooperative executor。
- Progress 通过 `AsyncStream<TransferProgress>` 或明确的 observation API 回传，必须在取消时 finish。

## 5. 文件系统语义规则

- 文件/目录 ID 必须稳定，不得用文件名作为主键。
- 文件名大小写、Unicode NFC/NFD、斜杠、冒号、保留名称、重名都要处理；不能只靠字符串拼接路径。
- 目录枚举必须分页，不能一次取完整个 Telegram channel/history。
- `NSFileProviderItemVersion` 的 contentVersion 与 metadataVersion 必须分开设计。
- 每个同步枚举器必须支持稳定 sync anchor；anchor 只能在对应变化已持久化后推进。
- `create/modify/delete/rename/move` 必须进入 operation journal。
- `fetchContents` 输出必须是 extension 可交付给系统的本地 URL，并符合系统要求；不要回传缓存临时路径后立即删除。
- `NSFileProviderPartialContentFetching` 在目标 SDK 上确认 availability 后再实现；请求范围、对齐范围和返回范围必须严格一致，不能返回不覆盖 minimalRange 的数据。
- 不得承诺所有媒体播放器都会触发 partial fetch。File coordination / clone 整体文件等路径可能导致系统请求完整文件。
- Provider 模式下系统有自己的本地物化/驱逐管理；不要另建一个无上限的完整副本缓存。

## 6. Telegram / API 规则

- 用户必须使用自己在 `my.telegram.org` 申请的 `api_id` / `api_hash`，禁止把个人 key 或 Telegram 官方客户端 key 提交到仓库。
- 不读取、导入或转换原 GramJS session 文件；TDLib session/database 是独立格式，用户需要在 TDLib 中重新授权。
- 不得在界面或文档中写死 Telegram 单文件大小限制；能力会受到 API/账号等级/当前政策影响。每个 part 大小必须通过配置/运行时限制管理。
- Telegram message/file reference 可能过期；优先用 TDLib 提供的更新机制刷新，不持久化易过期的 raw file reference 作为唯一定位。
- 远端文件删除必须校验账户、peer/channel、message ID 和所有 part 的归属。
- 所有 FloodWait / rate limit 应遵循服务端返回的等待时间；不要用高速盲重试。

## 7. 数据兼容规则

兼容基线必须保留原项目 README/PROJECT-NOTES 中确认的这些标识，直到完成真实旧数据 fixture 测试：

- root channel title：`Tele2Drive`（可能随用户配置改变，不作为唯一识别键）。
- channel marker：`#teledisco-v1`。
- legacy index 的 `app` 字段：`xerife-teledisco`（即使名称看起来过时，也不能随意替换）。
- 旧索引文件：`dados/indice.json`；Telegram channel 中保存 pinned index message。
- 文件 part 映射到 Telegram document messages；原项目说明中每个 part 约 1.9 GB 以下，实际使用应重新探测/配置。
- legacy encryption：AES-256-CTR file encryption；master key wrapper 使用 scrypt + AES-256-GCM。具体参数、nonce/counter 字节序、字段布局必须从旧源码提取，不能凭 README 臆测。

所有上面信息必须用真实旧索引、频道样本和测试 fixture 验证。严禁仅凭这个概要生成新协议并宣称兼容。

## 8. 加密实现规则

- 不自行发明密码学算法，不写自制 AES、CTR、GCM、scrypt 或 Argon2 实现。
- legacy decrypt 只按从旧源码提取并确认的参数实现；先建立已知明文/密文测试向量。
- legacy encrypted content 无认证标签，必须明确其完整性风险；必要时对明文/密文哈希做迁移校验。
- v2 新写入必须使用带认证加密（AEAD），推荐独立块 AES-GCM；AAD 绑定文件 ID、版本、块序号和长度。
- nonce 绝不能在同一 key 下重复；随机数生成使用系统安全随机源。
- passphrase KDF 必须是成熟、可参数化且带 salt 的实现；参数必须经过性能评估和版本化。
- 密码学密钥与 TDLib database encryption key 存 Keychain；不存 UserDefaults 或明文 SQLite。
- 忘记密码时不可暗示可恢复；恢复策略必须在设置 UI 中说明。

## 9. SQLite 与事务

- 生产数据库访问必须集中在 `IndexStore`。
- 所有多表状态变化在事务中提交。
- 使用 WAL、外键、合理 busy timeout；迁移有版本号且测试向前升级。
- 数据库路径放 App Group container 中的专用子目录；TDLib 自己的 DB 使用单独目录，不能跟业务 SQLite 共用。
- 持久化操作日志需包含 operation ID、状态、重试次数、幂等键、创建时间、错误分类；敏感字段加密或不存。
- 对远端索引 JSON 采用原子更新策略：先发出候选 revision，确认远端持久化后才推进本地 acknowledged revision。

## 10. 错误处理与日志

- 错误分为认证、权限、网络、限流、远端不存在、冲突、本地磁盘不足、加密失败、数据库损坏、系统 File Provider 错误、取消。
- UI 显示可操作错误，不展示堆栈或 secrets。
- OSLog 使用 subsystem/category；默认不记录文件内容、路径中的用户隐私、手机号、完整消息文本或 Telegram API 原始 payload。
- 日志中的文件标识用短 hash / opaque id；诊断包导出前必须脱敏。
- 对“远端已提交、本地未记账”的结果必须有 reconciliation 流程。

## 11. 测试规则

每个变更至少运行相关的：

```bash
# 仓库根目录：格式检查（.swift-format 已锁定 4 空格 / 120 列）
swift format lint --strict --recursive .

# Swift 包测试（各包独立）
(cd Packages/Domain && swift test)
(cd Packages/OrcaDriveCore && swift test)

# 真实 TDLib 离线集成测试（显式开启，需要已解析的 TDLibFramework）
(cd Packages/OrcaDriveCore && RUN_TDLIB_INTEGRATION=1 swift test --filter TelegramRuntimeIntegrationTests)
```

Xcode 工程（当前 scheme 为 `OrcaDrive`）：

```bash
xcodebuild -project OrcaDrive.xcodeproj -scheme OrcaDrive -destination 'platform=macOS' build
xcodebuild -project OrcaDrive.xcodeproj -scheme OrcaDrive -destination 'platform=macOS' test
```

具体 scheme/target 以工程实际名称为准；命令不存在时不能伪称通过。

必须为以下逻辑建立单元测试：index codec、unknown field preservation、path normalization、part range mapping、crypto vectors、merge conflict、operation journal recovery、cache eviction、retry/backoff。

必须有 macOS integration tests：File Provider domain registration、Finder enumeration、copy in/out、rename/move/delete、partial fetch、sleep/wake、network drop、extension restart。

真实 Telegram 测试必须使用专用测试频道和测试账号，先上传带随机标记的小文件，读取 hash 验证后再测试删除。

## 12. 代码风格

- 采用清楚的命名，不追求过度抽象。
- `final` 默认用于不需要继承的 class；优先 struct/enum/value types。
- 不在 UI 层做文件 IO、数据库 IO 或密钥派生。
- 避免全局可变状态和 singleton；唯一允许的进程级服务必须有明确生命周期注释。
- 不以 `try!`、强制解包或 `fatalError` 处理用户数据、网络或外部输入。
- 错误类型使用 `Error` enum / typed error；保留底层错误作为原因，不吞错误。
- 注释解释约束和非显然原因，而不是重复代码。
- 所有用户可见字符串进入 String Catalog，首版至少中文和英文可扩展。
- UI 反馈与错误提示必须遵循 `docs/UX-PRINCIPLES.md`（即时反馈、错误说明“原因 + 下一步”、可恢复优先、诚实状态）。

## 13. 依赖规则

- 每个外部依赖必须记录：用途、许可证、版本/tag/commit、是否带二进制、支持架构、最低系统、维护状态、替代方案。
- TDLibKit 需固定 Package.resolved；构建时检查二进制包含 `x86_64` 和 `arm64` slices。
- 不允许通过未固定的 `main` branch 作为生产依赖。
- 尽可能优先 Apple 系统 Framework。数据库优先评估 GRDB，但要固定版本并审计许可证。
- ~~macFUSE 仅为可选后端~~ —— **不实现 macFUSE**（ADR-006）；也不得重新引入为隐式依赖。

## 14. Git / PR 要求

每个 PR 或 AI 任务完成说明必须包含：

1. 修改了什么、为什么。
2. 修改的模块和依赖方向。
3. 执行了哪些命令、真实输出结果。
4. 哪些测试通过/未通过/未执行。
5. 是否影响旧格式兼容、密钥、文件系统行为或数据迁移。
6. 新增的风险、TODO、未验证假设。
7. 如影响协议或架构，更新 ADR 与文档。

禁止说“应该能编译”“理论上通过”作为测试结果。

## 15. 工作流

- 开始任务前读相关 docs 与 ADR，不重复造一套设计。
- 先实现可测试的核心逻辑，再接系统 Extension 和 UI。
- 先写测试或 fixture，再改兼容协议。
- 对跨进程/系统 API/TDLib API 等高不确定工作，先提交独立 Spike，不并入大规模重构。
- 未完成验收条件不得把阶段标为 Done。

## 16. 当前阻塞门禁

在以下事项验证前，不得宣称可以发布：

- [ ] 原 Tele2Drive `index-store.js` / `cifra.js` 源码审计完成，真实 schema 和 crypto 参数有 fixture。
- [ ] 原项目许可证对移植/修改版本再分发的授权边界已确认。
- [ ] TDLibKit 在当前 Xcode 对 Intel x86_64 + Apple Silicon arm64 可构建。
- [ ] File Provider extension target 在 macOS 12.3+ 实际注册并可 Finder 读写。
- [ ] `NSFileProviderPartialContentFetching` availability 与签名已从目标 SDK 确认。
- [ ] App + File Provider Extension 的 TDLib 单实例所有权方案已验证。
- [ ] 真正的断网、崩溃恢复、重复上传与索引回滚测试通过。
- [ ] Developer ID 签名、公证与 extension 权限在干净设备上验证。
