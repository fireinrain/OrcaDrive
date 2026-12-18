# Phase 0 证据记录：TDLibKit / TDLib（2026-12-17）

> 对应 `docs/16-风险与技术验证清单.md` 中的 R2、R13 与 Phase 0 证据要求。
> 本记录只包含真实执行结果；未验证项明确列出。

## 环境

- 主机：Intel Mac（`uname -m` = `x86_64`）
- 系统：macOS 14.8.9（23J631）
- Xcode 16.2（16C5032a），macOS SDK 15.2
- Swift 6.0.3

## 固定版本

| 组件 | 版本 / 修订 |
|---|---|
| TDLibKit | tag `1.5.2-tdlib-1.8.71-f10611ee`，commit `8654ff603ad156047b2758ac2e2701687c6b2130` |
| TDLibFramework | `1.8.71-f10611ee`，commit `83b6df6d95320ca42acb1898d67d1c7a6d1c4182` |
| TDLib | 1.8.71-f10611ee |

`Package.resolved` 已生成并随工程保存。

## 二进制架构（`lipo -info`）

Framework 切片：`macos-arm64_x86_64/TDLibFramework.framework`

```text
Architectures in the fat file: ... are: x86_64 arm64
Mach-O universal binary with 2 architectures: [x86_64:current ar archive] [arm64]
```

- macOS 二进制大小约 196 MB（静态归档）。
- 二进制 SHA-256 前缀：`7ba637ead3ee0e3112817c3c8475abe903f836dc4db728900db1220098940afd`。
- 结论：**R2（Intel x86_64 缺失）未发生**；macOS 切片同时包含 `x86_64` 与 `arm64`。

## 构建与运行

最小 Spike 工程（仅依赖 TDLibKit）在 Intel Mac 上：

- `swift build` 成功（约 142 秒）。
- 可执行文件运行成功，输出 `TDLibKit linked`，退出码 0。
- 真实 TDLib 客户端集成测试（`RUN_TDLIB_INTEGRATION=1 swift test --filter TelegramRuntimeIntegrationTests`）通过：
  - 初始化 TDLib 数据库（临时目录、加密 key）后到达 `authorizationStateWaitPhoneNumber`；
  - `closeClients()` 后进入 `authorizationStateClosing` → `authorizationStateClosed`；
  - 未连接任何真实 Telegram 账号。

## 已发现的问题与约束

1. **链接器告警（未解决）**：TDLibFramework 的目标文件按 macOS 15.0 构建，而包目标为 macOS 12.0：
   `object file ... was built for newer 'macOS' version (15.0) than being linked (12.0)`。
   这意味着在 macOS 12.3 最低目标上的运行兼容性**未验证**，需要在 12.3/13/14 真机确认；Sonoma 14.8.9 实测可运行。
2. **TDLibKit DTO 编码缺陷**：`DTO.make(with:)` 默认使用未配置的 `JSONEncoder`，会发送 camelCase 字段名，TDLib 静默忽略并报“Valid api_id must be provided”。
   本工程在 `TelegramRuntime` 中始终注入 `keyEncodingStrategy = .convertToSnakeCase` 的 encoder。升级 TDLibKit 时必须重新验证此行为。

## 未验证项

- TDLib 在 macOS 12.3 上的真实运行（仅有链接告警证据）。
- 真实 Telegram 账号登录、2FA、频道发现、上传/下载（需要专用测试账号）。
- `inputFileGenerated` / `writeGeneratedFilePart` / `downloadFile(offset:limit:)` 在 TDLibKit 的 Swift surface。
- File Provider Extension / XPC 目标链接 TDLibFramework 的签名与沙盒行为。
