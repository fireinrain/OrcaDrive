# 04 — TDLib 与 Telegram 接入设计

## 1. 为什么用 TDLib

TDLib 是 Telegram 官方维护的完整客户端库，负责网络、授权、更新、消息和文件能力，应用通过异步 API 与它交互。TDLibKit 是社区维护的 Swift wrapper，提供 Swift 类型和 async/await 风格；它不是 Telegram 官方 Swift SDK，底层仍是 C++ TDLib。

参考：
- TDLib getting started：<https://core.telegram.org/tdlib/getting-started>
- TDLib file API：<https://core.telegram.org/tdlib/docs/>
- TDLibKit：<https://github.com/Swiftgram/TDLibKit>

## 2. TDLibKit 引入前的 Spike

在正式引入 Package 前验证：

1. TDLibKit 当前版本可在本项目的 Xcode/Swift 版本构建。
2. 包含 `x86_64` 与 `arm64` slice；若只有单一架构，无法满足 Intel Mac。
3. deployment target 与 macOS 12.3 一致。
4. 其 TDLibFramework 是否包含正确的 macOS framework binary、签名方式和资源。
5. Swift APIs 是否覆盖授权 state、getChats、getChatHistory、sendMessage、downloadFile、writeGeneratedFilePart、finishFileGeneration、setFileGenerationProgress。
6. 错误类型是否能区分 Telegram RPC error、网络断开、FloodWait 和取消。
7. TDLib DB 是否能通过 Keychain 保存 `database_encryption_key`。
8. File Provider Extension / XPC target 是否可合法链接和运行 TDLibFramework。

若 TDLibKit wrapper 缺少 API：优先提交上游 PR 或创建薄的本地 adapter/fork；不要绕过 TDLib 重新实现 MTProto。

## 3. 运行时所有权

TDLibKit 文档说明 `td_receive` 只能由单一线程调用，并建议创建一个 `TDLibClientManager` 来接收多个 client 的返回值。TDLib C++ `ClientManager::receive` 也要求不能被多个线程同时调用，并要求按收到顺序应用 update。

因此：

- 每个进程最多一个 manager。
- 本产品对一个 Telegram 账号最多一个活跃的 TDLib database owner。
- 账号数据库目录不能被主 App 和 Extension 同时打开。
- update 顺序必须在 adapter 内保持。
- 所有请求必须有 `requestID` / continuation matching；超时不能误把迟到结果匹配到新请求。
- 生命周期停止时先停止接收业务请求，再 close client，等待 authorizationStateClosed/TDLib close 完成。

推荐接口：

```swift
protocol TelegramRuntimeClient: Sendable {
    func start(configuration: TelegramConfiguration) async throws
    func authorizationEvents() -> AsyncStream<AuthorizationState>
    func login(_ input: LoginInput) async throws
    func listChats(cursor: ChatCursor?) async throws -> Page<TelegramChat>
    func listMessages(in peer: PeerIdentity, cursor: MessageCursor?) async throws -> Page<TelegramMessage>
    func sendDocument(_ request: SendDocumentRequest) async throws -> SentDocument
    func downloadRange(_ request: DownloadRangeRequest) async throws -> LocalRange
    func close() async
}
```

这只是领域级契约，不应直接暴露 TDLib 的 `Chat`、`Message`、`File` 自动生成类型。

## 4. 数据库初始化

TDLib 初始化参数应由固定配置提供：

- `database_directory`：TDLib database 专用目录。
- `files_directory`：TDLib 下载/上传文件缓存目录。
- `database_encryption_key`：随机生成后放 Keychain，TDLib API 支持 DB encryption key。
- `api_id` / `api_hash`：用户输入并安全存储。
- `system_language_code` / `device_model` / `application_version`。
- `use_file_database`、`use_chat_info_database`、`use_message_database` 按需启用。
- `use_test_dc=false`，生产环境只连接正式 Telegram。

不要把业务 SQLite 和 TDLib DB 放在同一个目录或使用同一个 schema。TDLib 的 DB 迁移和缓存清理由 TDLib 管理。

## 5. 授权 state machine

必须将 TDLib authorization state 映射到领域状态：

```text
notConfigured
  -> waitingParameters
  -> waitingEncryptionKey? (取决于 TDLib state)
  -> waitingPhoneNumber
  -> waitingCode
  -> waitingPassword
  -> waitingRegistration? (若账号需要)
  -> ready
  -> closing / closed
```

真实状态名依当前 TDLib version；adapter 负责映射。UI 不直接处理 raw JSON update。

- QR 登录：需验证 TDLib API 是否支持 `requestQrCodeAuthentication`，以及 TDLibKit 当前 wrapper 是否暴露；不要把 GramJS 的 QR 流程当作 TDLib 相同实现。
- 手机号：正确使用 E.164，不假设国家码。
- 验证码/密码：只在安全输入控件中短暂持有，禁止日志。
- 取消登录：清理临时状态，但不要无意删除历史文件。
- API credentials 改动：会影响授权 session，需提示需要重新登录。

## 6. 发现 Tele2Drive 存储空间

旧版公开说明确认：
- root 私有 channel 显示名通常是 `Tele2Drive`。
- channel marker 保留 `#teledisco-v1`。
- marker 用于重新找到 channel；只改频道标题不应造成重复建盘。
- pinned message 存储 index。
- 历史 index 内 `app` 字段为 `xerife-teledisco`，其保留是刻意为兼容。

发现流程：

1. 通过 TDLib 列出用户可访问的 chats/channels（分页）。
2. 对候选 channel 获取有限范围消息/描述/置顶消息。
3. 根据 marker 精确识别，不能只依赖名称。
4. 检查 pinned index 的格式、marker、revision 和 hash。
5. 如果有多个候选 marker，要求用户选择，不自动合并。
6. 找到后将 TDLib peer identity 转换为内部 `PeerIdentity`，保留与旧协议相同的可定位信息。

## 7. 文件消息与元数据

每个文件通常对应 Telegram document message；一个逻辑大文件可分成多个 part，各 part 各自存成 Telegram document message。需要读取 message content、document attributes、file size、file name、MIME type、caption 和 message id。

禁止把 TDLib 本地 `file_id` 当作跨设备持久唯一 ID。应持久化远端 message locator（peer/channel identity + message id）及可用的 stable unique id；重新下载时通过 message 再次取得 TDLib 当前的 file object/file reference。

文件引用过期时优先让 TDLib 根据消息上下文刷新，不应在业务代码中自行拼装过期 file_reference。

## 8. 上传文件：两条可行路径

### 路径 A：TDLib `inputFileGenerated`（推荐先 Spike）

TDLib 有 `inputFileGenerated` 输入类型。TDLib 发出 `updateFileGenerationStart` 后，应用按 generation ID 提供文件字节；若 Extension 无法直接访问 TDLib 指定的目标文件路径，可调用 `writeGeneratedFilePart(generation_id, offset, data)`；用 `setFileGenerationProgress` 通知前缀进度，最后 `finishFileGeneration`。TDLib 文档说明 `writeGeneratedFilePart` 通常比直接写目标文件慢，但它支持应用把生成数据分块交给 TDLib。

用途：从 File Provider 提供的临时 content URL 使用 FileHandle/异步读取按块泵给 TDLib，避免再复制一份完整 staged file。

注意：这不是绝对“零磁盘”。File Provider 系统本身可能将输入物化/暂存；TDLib 也可能在自己的 files directory 中管理数据。必须实测峰值磁盘空间和取消行为。

### 路径 B：临时文件 `inputFileLocal`

若 generated-file 流程不稳定，使用 File Provider 提供的 source URL 或一个受限 staging file，再用 `inputFileLocal` 上传。采用专门 staging 目录、磁盘空间预检、上传完成后安全清理。绝不可把未完成文件纳入已提交 index。

## 9. 下载与局部范围

TDLib `downloadFile` 提供 `offset`、`limit` 和 `synchronous` 参数；`localFile` 有下载 offset/prefix size 等信息。应用可针对某个范围启动下载并监听 `updateFile`，读取 TDLib 管理的 local file path 中对应数据。

建议：

- 使用 `synchronous=false` 启动任务，靠 update stream 判断指定范围何时可用。
- 为每个文件维护 download state 和 range waiter。
- 相邻/重叠请求可合并为一个 range job。
- 如果 TDLib 的下载 offset 对齐到内部块，实际返回范围必须再裁剪到 Provider 需要的范围。
- 多 part 逻辑文件要先根据逻辑 offset 计算 part index + part-local offset。
- 读取完成后不要立即删除 TDLib path；它由 TDLib 自身生命周期管理。
- 若文件加密，必须将密文 offset 映射到明文 offset，特别是 GCM 每块标签增加额外字节时。

## 10. 上传 message 和 index 顺序

上传顺序必须是：

1. 建立 pending operation。
2. 准备 part manifest。
3. 上传每个 part 的 message document。
4. 保存每个返回的 remote locator。
5. 验证所有 part 完成。
6. 生成新 index revision。
7. 发布 index pinned message（或按原协议编辑原 pinned message）。
8. 确认远端 index 更新成功。
9. 最后标记本地 op committed 并返回 Provider 完成。

如果步骤 6–8 失败，启动 reconciliation；不能重复上传所有 part。

## 11. 限流和重试

- 对 FloodWait/429 等服务端等待信号按返回时间延迟，不要固定 1 秒轮询。
- 网络断开使用指数退避 + jitter，并设置最大等待上限。
- 对 `FILE_REFERENCE_EXPIRED` 之类错误，重新从 message 获取可用 file reference 后重试。
- 权限、频道被删、账号封禁等永久错误不得无限重试。
- 所有重试任务持久化到 operation/download queue。
- 每个 Telegram API action 有合理并发限额，且支持全局暂停。

