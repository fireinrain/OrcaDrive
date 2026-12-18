# 开发任务总表（Issue Backlog）

> 规则：任务只有满足验收标准并附真实命令输出后才能关闭。`BLOCKED` 表示依赖 Spike、许可或外部验证，不得假装完成。
>
> 图例：✅ 已验证完成 · ◐ 部分完成（括号内为缺口） · ⛔ 阻塞（需人工/外部验证） · ☐ 未开始
>
> 注意：按 ADR-007，Tele2Drive 兼容相关条目（TDN-203、TDN-402–404 等）不再是项目目标；其历史状态保留，代码将在协议切换完成后移除。

## Epic 0 — 项目合规与工程基线

- [ ] TDN-001 审查 Tele2Drive 原始 LICENSE 与 `LICENCA.txt`，确认个人使用、派生实现、公开再分发、商标/署名边界。  ✅ 项目所有者决定（2026-12-17）：本项目开源免费发布；署名与不冒充原版的边界见 docs/19
- [ ] TDN-002 决定项目名称、Bundle ID、开发团队、App Group ID、File Provider domain identifier。  ✅ 名称 OrcaDrive；Bundle ID com.fireinrian.orcadrive；Team GLQUWM84GD；App Group GLQUWM84GD.com.fireinrian.orcadrive；domain identifier 为 space-<uuid>
- [ ] TDN-003 固定 Xcode、Swift、macOS SDK 版本；建立 Intel 与 Apple Silicon 构建矩阵。  ◐ 版本已记录（verification/2026-12-17-environment.md）；CI 矩阵未建立
- [ ] TDN-004 创建只含无价值测试文件的 Telegram 测试账号/频道；明确破坏性测试授权流程。  ⛔ 需要真实测试账号
- [ ] TDN-005 建立依赖清单与 SBOM 模板，锁定所有 Swift Package 和二进制依赖版本。  ✅ docs/DEPENDENCIES.md

## Epic 1 — 技术 Spike（发布前门禁）

- [ ] TDN-101 在目标 Xcode 上构建 TDLibKit；检查 TDLibFramework 是否包含 `x86_64` 与 `arm64` slices。  ✅ 双架构切片已验证（verification/2026-12-17-phase0-tdlibkit.md）
- [ ] TDN-102 使用 TDLibKit 完成一次真实账号登录、授权持久化、重启恢复和注销。  ◐ 用户实测登录成功（2026-12-17）；重启恢复与注销未验证
- [ ] TDN-103 确认 TDLibKit 是否暴露 `inputFileGenerated`、`updateFileGenerationStart`、`writeGeneratedFilePart` 与下载 offset/limit API。  ✅ inputFileGenerated/writeGeneratedFilePart/downloadFile(offset,limit)/readFilePart 均已确认
- [ ] TDN-104 用生成式上传 API 从 `InputStream` 或文件句柄上传测试文件，测量内存峰值和吞吐。  ⛔ 需要真实账号（上传）
- [ ] TDN-105 建立最小 File Provider Extension target；注册 domain、Finder 枚举、创建、下载、删除。  ◐ target 已建立并嵌入；domain 注册/移除与 user-visible root 已通过 App 宿主运行时测试；Extension 现已正确初始化服务（App Group + SQLite，needs-auth: no），但系统仍报告根 item 的 itemKindMismatch，需在可读取 Extension 日志的环境继续定位
- [ ] TDN-106 在目标 SDK 确认 `NSFileProviderPartialContentFetching` 的 availability、签名与真实回调行为。  ◐ SDK availability 已确认（macOS 12.3）；运行时回调未验证
- [ ] TDN-107 验证 File Provider Extension 与 XPC Service 的连接、沙盒、签名、唤醒和 Extension 单独启动行为。  ◐ Agent target 已嵌入；App 已改为经 Agent 访问 TDLib（单 owner），App→Agent 运行时 XPC 已验证；Extension→Agent 未验证
- [ ] TDN-108 如果 XPC Agent 不可行，验证 Extension 单独拥有 TDLib runtime 的替代架构。  ◐ App→Agent 已验证可行；Extension→Agent 待验证，暂不需要替代架构
- [ ] TDN-109 在 Intel Mac + Sonoma 上验证 TDLibKit / File Provider；Apple Silicon 补充验证。  ◐ Intel Sonoma 构建已通过；Finder 运行时验证未做
- [ ] TDN-110 用受控样本测量 Finder 文件协调对 partial fetch 的影响，验证至少一种播放器/读取客户端。  ⛔ 需要真实播放器测试

## Epic 2 — Domain 与持久化

- [ ] TDN-201 建立 `DriveItem`、`RemoteLocator`、`PartDescriptor`、`Revision`、`OperationRecord` 领域模型。  ✅
- [ ] TDN-202 实现路径规范化、Unicode 名称处理、大小写冲突和非法字符测试。  ✅
- [ ] TDN-203 导入原版真实 `indice.json` fixture；未知 JSON 字段往返不丢失。  ⛔ 不实现（ADR-007：不与 Tele2Drive 兼容）
- [ ] TDN-204 审计旧 `index-store.js`，生成完整 schema 文档和版本化 fixture。  ✅ 审计记录保留；相关代码已按 ADR-007 移除
- [ ] TDN-205 设计 SQLite schema、迁移、WAL、外键与事务测试。  ✅
- [ ] TDN-206 建立持久化 operation journal 与启动 reconciliation。  ✅

## Epic 3 — TelegramCore

- [ ] TDN-301 创建唯一 `TelegramRuntime` 所有者与 TDLib 生命周期状态机。  ✅
- [ ] TDN-302 实现授权、验证码/2FA 交互、登出、session 恢复。  ◐ 授权动作与代理（系统自动发现 / SOCKS5 / HTTP）已实现并测试；真实登录未验证
- [ ] TDN-303 实现频道/超级群发现与 Tele2Drive marker 识别。  ◐ chats/pinned API 已实现；marker 自动识别待实现
- [ ] TDN-304 实现消息元数据读取与 Telegram 文件定位器持久化。  ◐ 消息映射与 locator 持久化已有；真实数据未验证
- [ ] TDN-305 实现 generated-file 上传适配层和取消/进度。  ◐ generated-file 上传、有界流式读取、增量 SHA-256 与进度已实现并测试；真实上传未验证
- [ ] TDN-306 实现下载、offset/limit、临时文件安全清理。  ◐ offset/limit 下载已实现；真实下载未验证
- [ ] TDN-307 实现 FloodWait、重试分类、网络恢复和限流策略。  ◐ 错误分类、下载退避重试、上传失败转 needsReconciliation 已实现并测试；网络恢复流程未完整

## Epic 4 — Transfer / Crypto / Cache

- [ ] TDN-401 实现 part mapping 与 byte range 纯函数。  ✅
- [ ] TDN-402 建立旧 AES-CTR 精确测试向量；从 `cifra.js` 确认 counter/endian/nonce/密钥长度。  ✅ 曾验证与原作者向量一致；按 ADR-007 代码已移除
- [ ] TDN-403 建立旧 scrypt + AES-GCM key wrap 精确测试向量。  ⛔ 不实现（ADR-007）
- [ ] TDN-404 实现只读 legacy decrypt；未知参数拒绝猜测。  ⛔ 不实现（ADR-007）
- [ ] TDN-405 设计版本化 AEAD chunk envelope 与 nonce 分配。  ✅ V2FileFormat + 流式加解密 + 加密上传/范围读取（分块 AES-GCM + AAD + 唯一 nonce）已实现并测试
- [ ] TDN-406 实现有界并发 TransferScheduler、幂等键与重启恢复。  ◐ 有界并发与幂等键部分实现
- [ ] TDN-407 实现分块磁盘缓存、LRU/配额、原子写入和校验。  ✅ 内存与磁盘 LRU、配额、原子写入、SHA-256 校验、跨启动元数据已实现并测试
- [ ] TDN-408 实现明文/密文哈希校验与损坏检测。  ✅ 明文 SHA-256 持久化并在整文件读取时校验；v2 GCM 每块认证；范围读取不宣称整文件完整性

## Epic 5 — File Provider

- [ ] TDN-501 实现 `NSFileProviderReplicatedExtension` 基础注册与生命周期。  ◐ principal、生命周期与域注册/移除 UI 已实现；域注册/移除、Extension 启动与 user-visible root 已运行时验证；Finder 显示未验证
- [ ] TDN-502 实现稳定 item identifier、父目录和分页 enumerator。  ✅ 稳定 item identifier、父目录、分页 enumerator
- [ ] TDN-503 实现 sync anchor / persisted page state。  ◐ anchor 编解码与持久化变更序列已有；真实系统交互未验证
- [ ] TDN-504 实现 `fetchContents` 与临时文件物化。  ◐ fetchContents 已实现；加密文件可经共享钥匙串密钥解密（共享组已在 App 宿主验证）；临时目录路径未在系统中验证
- [ ] TDN-505 实现 partial content fetching（SDK/环境允许时）。  ◐ partial fetch 与 v2 加密范围读取已实现并测试；真实 reader 路径未验证
- [ ] TDN-506 实现 create/modify/rename/move/delete 与 operation journal。  ✅ create/modify/rename/move/delete 已实现并测试（含 File Provider modifyItem 接线）
- [ ] TDN-507 实现远端变化 signal、增量枚举和冲突呈现。  ◐ 变更信号由 enumerator 提供；OrcaIndexStore 已实现 revision 校验/发布/回读；SyncCoordinator 已实现多设备合并与冲突持久化；冲突呈现 UI 有基础实现
- [ ] TDN-508 实现系统驱逐/重新下载、本地副本状态与离线体验。  ◐ 磁盘缓存 TTL/配额驱逐已实现并测试；系统驱逐状态与离线体验未实现

## Epic 6 — Sync 与 UI

- [ ] TDN-601 设计三方合并算法和可重复确定性测试。  ✅ 骨架合并器 + 冲突检测测试
- [ ] TDN-602 实现 tombstone、冲突副本与手动解决 UI。  ◐ 冲突持久化（SQLite v3）、三种解决动作、冲突中心 UI、tombstone 恢复与最近删除列表已实现并测试；运行时 UI 未验证
- [ ] TDN-603 实现 SwiftUI Onboarding、Telegram 登录、云端空间和设置。  ◐ 主界面骨架已建立并通过运行时 UI 测试（侧边栏导航、备份提示）；完整页面与交互验收未完成
- [ ] TDN-604 实现传输队列、任务暂停/恢复/取消和错误恢复指引。  ◐ 事件中心、列表 UI、取消、暂停/恢复、错误分类/恢复指引、恢复队列与手动对账均已实现并测试；运行时 UI 未验证
- [ ] TDN-605 实现菜单栏状态、启动项和诊断导出。  ◐ 菜单栏与脱敏诊断导出已实现；启动项与运行时 UI 未验证
- [ ] TDN-606 所有 UI 字符串迁移 String Catalog，提供中文/英文。  ◐ String Catalog 已建立；未全量校验

## Epic 7 — macFUSE（⛔ 不实现：ADR-006 决定仅使用 File Provider）

- [ ] TDN-701 验证当前 macFUSE 版本、Intel/Apple Silicon 架构和 Sonoma 安装路径。  ⛔ 不实现（ADR-006）
- [ ] TDN-702 实现独立 FUSE adapter，不与 File Provider 的状态模型耦合。  ⛔ 不实现（ADR-006）
- [ ] TDN-703 测试 POSIX read/write/rename/unlink/locking/seek/fsync 语义。  ⛔ 不实现（ADR-006）
- [ ] TDN-704 设计与 Provider 共享 operation journal 的互斥和冲突策略。  ⛔ 不实现（ADR-006）

## Epic 8 — 发布与运行质量

- [ ] TDN-801 建立单元、集成、故障注入和真实账号测试流水线。  ◐ scripts/verify.sh + GitHub Actions 已建立（本地验证通过）；集成/故障注入/真实账号流水线未建立
- [ ] TDN-802 完成隐私数据清单、威胁模型和敏感日志审查。  ◐ OSLog 分类日志/脱敏已接入并测试，docs/PRIVACY.md 数据清单已完成；完整日志审查未完成
- [ ] TDN-803 完成 Intel / Apple Silicon Release 构建与依赖签名审查。  ☐
- [ ] TDN-804 完成 Developer ID 签名、公证、Gatekeeper 干净机器验证。  ☐
- [ ] TDN-805 完成卸载、域移除、保留/清除数据选项及恢复流程。  ☐
- [ ] TDN-806 完成用户文档、故障排查、已知限制和许可证/署名文件。  ◐ docs/USER-GUIDE.md 草稿与限制说明已完成；许可证/署名文件待授权确认

## Definition of Done

- 任务范围、失败条件和数据影响已经明确。
- 新增逻辑有相应测试；文件协议/加密/同步逻辑必须使用 fixture。
- 在声明的平台和架构运行实际构建/测试命令。
- 无 secrets、个人信息或文件内容进入日志。
- 兼容性变化更新 `docs/05`、相关 ADR 和 changelog。
- 任务说明列出真实测试结果和未验证风险。
