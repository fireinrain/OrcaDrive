# 06 — Apple File Provider 实现设计（主路线）

## 1. 角色与边界

File Provider 把远程文件提供给 Finder 和其他 App 使用。macOS 主路线采用 `NSFileProviderReplicatedExtension`，不使用 macOS legacy `NSFileProviderExtension` 类。Apple 文档明确指引 macOS 使用 replicated extension。

Provider 的本地文件是系统管理的 replica：可能处于 dataless（仅元数据/placeholder）或 materialized（内容已落地）状态。系统负责一部分本地文件生命周期，但应用依然需要实现远端同步、状态、内容获取、用户操作和冲突处理。

## 2. 目标版本

- Replicated File Provider：macOS 11+。
- `NSFileProviderPartialContentFetching`：技术资料标注 macOS 12.3+；因此暂定 minimum deployment target macOS 12.3。
- 目标设备 Sonoma 14.8.9 可覆盖该基线，但必须在真实 Intel Mac 上验证 Xcode project target、File Provider registration、Finder 与 partial reads。

## 3. Xcode Targets 建议

1. `OrcaDrive` — macOS App。
2. `OrcaDriveFileProvider` — File Provider Extension target。
3. `TelegramAgent` — XPC Service（如果 Spike 证明可行）。
4. `SharedContracts` / Swift Packages — 共享模型和接口。
5. Tests — Unit / Integration。

File Provider extension 的 target/template、extension point、Info.plist、entitlement 和 signing 以当前 Xcode 实际模板为准；不要从旧 iOS 教程复制配置。对于 macOS replicated extension，principal class 应继承 `NSObject` 并实现 `NSFileProviderReplicatedExtension` 和相关协议，而不是 subclass `NSFileProviderExtension`。

## 4. Domain 注册

一个 Telegram 账号/一个逻辑网盘实例对应一个 `NSFileProviderDomain`。若未来支持多个账号或多个云盘，可用多个 domain 区分。

主 App 配置流程：

1. 授权成功且存储空间已识别。
2. 生成稳定 domain identifier（不包含手机号、用户名等敏感字段；可用随机 UUID 与 Keychain 映射）。
3. 调用 `NSFileProviderManager.add` 注册 domain。
4. 显示注册/移除结果。
5. 登出时先确认 pending operations，再由用户选择移除 domain（是否保留本地 materialized files 需按系统行为验证）。

一个 provider 可通过 domain 代表多个账号或存储位置。不要让两个账户共享相同 domain identifier。

## 5. 核心协议实现

当前 SDK API 以 Xcode 生成头文件/官方文档为准。设计职责如下：

- `NSFileProviderReplicatedExtension`：extension 生命周期、`item(for:)`、`fetchContents`、`createItem`、`modifyItem`、`deleteItem`、`invalidate` 等。
- `NSFileProviderEnumerating`：列目录、分页、working set/其他 enumeration。
- `NSFileProviderItem`：每个文件/目录的元数据和版本。
- `NSFileProviderPartialContentFetching`：按范围提供内容（macOS 12.3+）。
- `NSFileProviderIncrementalContentFetching`：若远端已有内容可以增量变更时再实现；不要在首版为了节省带宽做未经验证的复杂 patch。
- `NSFileProviderServicing` / `NSFileProviderService`：可作为 App 与 Extension 的自定义沟通通道备选。

### Item 必需字段

- `itemIdentifier`：稳定内部 UUID；根目录使用系统规定 root identifier。
- `parentItemIdentifier`：稳定父目录 ID。
- `filename`：Finder 名称。
- `contentType` / type identifier：准确的 UTI/UTType。
- `documentSize`：逻辑文件大小。
- `creationDate` / `contentModificationDate` / `lastUsedDate`（可用则提供）。
- `isDirectory` / `isPackage` 等属性。
- `itemVersion`：contentVersion 与 metadataVersion 必须可区分。
- `capabilities`：根据服务能力报告可读、可写、可删、可重命名、可移动；不能一律返回所有能力。

## 6. Enumerator 与 Sync Anchor

每个目录枚举器要提供：

- 稳定排序规则（例如按名称 + stable ID）。
- page size 上限。
- opaque page token（仅表示当前页位置）。
- opaque sync anchor（表示远端 change log 已处理到哪个 revision）。
- full enumeration 与 changes enumeration 区分。

同步锚点不能仅用当前时间戳。应由应用 change sequence/revision 转换为可编码 opaque anchor；只有在该 sequence 的变更已进入持久化 SQLite 快照后，才推进 anchor。

当 Telegram index 发生变化时：

1. 将更新持久化为 `sync_changes`。
2. 更新对应 Item snapshot。
3. 提交 SQLite transaction。
4. 调用 `NSFileProviderManager.signalEnumerator(for:)` 或当前 SDK 对应方法通知系统重新枚举相关 container。

不能先 signal 再写数据库，否则 Finder 可能看到旧列表。

## 7. fetchContents（完整内容）

- 校验 item ID 和 contentVersion。
- 计算逻辑文件的所有 remote part。
- 建立本地 materialization destination file。
- 调用 TransferEngine 下载所需全部 part，或支持并行写入到正确偏移。
- 加密文件先按格式解密并完整性校验。
- fsync/关闭 file handle（按必要性）后再 completion。
- 成功时返回本地 URL 和更新的 item。
- 失败时返回类型化错误，清理半成品；不能把不完整文件标记为 complete。

目标 URL 与 File Provider 系统规定的目的路径/回调契约要严格遵循，不能擅自放在应用 cache 并在回调后清除。

## 8. Partial Content Fetching

Apple 的 `NSFileProviderPartialContentFetching` 允许系统只请求一段文件数据。官方说明：应用使用 POSIX `read` 读取文件局部时可触发部分下载；如果应用 clone 整份文件或通过 file coordination 读取，系统可能请求完整文件。因此部分下载不是所有打开方式的保证。

接口核心参数包括 `minimalRange`、`aligningTo`、options，以及 completion 返回的 URL、item、实际 range 和 materialization flags。实现原则：

1. 以 64-bit offset/length 计算范围，检查溢出。
2. 将请求范围对齐到 Provider 允许的 alignment；实际返回范围必须覆盖 minimalRange。
3. 逻辑文件 range → part manifest 映射。
4. 远端 range 可并发读取，但限制每个文件并发和总并发。
5. 解密需要按加密格式映射 range；GCM chunk 模式应读取完整加密块，验证 tag 后再截取明文请求范围。
6. 将实际输出写到系统要求的临时 URL，并返回准确 materialization flags。
7. 版本过期、远端内容改变时拒绝返回混合版本数据，触发 retry/重新获取 item。
8. 如果文件为旧 CTR 加密，需使用兼容测试证明 offset 到 counter 的映射正确。

### 视频播放现实限制

部分 range fetching 能让支持 POSIX read 的应用更快开始读取，但播放器是否 seek、是否通过 coordinated read、是否 clone 整文件由调用方行为决定。测试 QuickTime、IINA/VLC（按用户实际常用播放器）、Finder Quick Look 和 Preview；不承诺所有播放器都可无完整下载播放。

## 9. Create / Modify 操作

- 收到 create/modify callback 时先分配 opID 并落盘。
- 对来源 `URL` 使用安全的文件句柄/范围读取；不要假设 URL 在 callback 完成后仍有效。
- 用 `inputFileGenerated` + `writeGeneratedFilePart` 流式提供数据，或受限 staging file 作为 fallback。
- 返回的 `Progress` 必须支持 cancellation；取消后对 TDLib generation 和本地 file handle 做清理。
- 上传过程中 Provider 的 item metadata 应体现 pending/uploading。
- 远端 message/parts 完成且 index commit 后，才将 Item version 更新为 committed。
- 如失败，要保留 pending state，并让 Finder/用户知道如何重试。

## 10. Delete / Rename / Move

- Delete：默认 soft delete/tombstone。删除远端 Telegram messages 可放在可恢复窗口之后，并且用户可配置。
- Rename：索引元数据变更优先，不重新上传内容；若还需改对应频道标题，单独记录 operation。
- Move：如果逻辑目录映射不同 Telegram channel，移动可能要求重发 message 或更新跨频道索引引用；先按真实旧实现确认。不能默认“只改数据库字段即可”。
- File Provider 的 `NSFileProviderModifyItemOptions` / `NSFileProviderCreateItemOptions` / `NSFileProviderDeleteItemOptions` 必须按传入 options 正确处理。
- 所有变更支持重试、冲突和 operation journal。

## 11. App 与 Extension 通信

优先次序需通过 Spike 决定：

A. `TelegramAgent.xpc` 独占 TDLib；主 App 和 File Provider Extension 作为 client。
B. File Provider Extension 独占 TDLib，主 App 通过 `NSFileProviderService` 与 Extension 交互。
C. 若必须两进程分开使用 TDLib，必须各自独立数据库目录并论证授权 session 的并行安全；禁止共享一个 TDLib DB 目录。

共享 App Group：只放 SQLite 与配置快照/命令队列。共享 Keychain group：访问凭据需要明确 entitlement。不要把 `TDLibClient` object、FileHandle 或 NSProgress 从一个进程跨到另一个进程。

## 12. Extension 生命周期

- `invalidate()` 应取消无必要的任务、释放系统资源、保存 operation checkpoint。
- 系统可以重建 Extension；不可依赖 init 次数、单例常驻或 App 主进程状态。
- 长任务要通过 durable operation journal 恢复。
- Network unavailable / agent unavailable 时返回适当可重试错误。
- 不允许 Extension 被终止导致“远端已上传但本地 index 未提交”无法恢复。

## 13. 必须的 Spike 测试

- 在 macOS 12.3+ 实际注册一个最小 domain。
- Finder 中出现位置并列出 1000+ items 分页。
- copy in/out、rename、move、delete、restore。
- 系统杀 extension / logout / sleep wake 后恢复。
- POSIX reader partial request；验证 minimalRange 和实际返回范围。
- coordinated reader 完整 materialization 路径。
- extension 与主 app 的 XPC/NSFileProviderService 通信。
- Intel x86_64 / Apple Silicon arm64 二进制运行。

