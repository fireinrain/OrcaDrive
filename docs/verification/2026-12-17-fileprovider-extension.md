# Phase 0 证据记录：File Provider SDK 与 Extension target（2026-12-17）

> 对应 `docs/16-风险与技术验证清单.md` 的 R5，以及 `docs/06-File-Provider实现.md` 的版本目标。

## 环境

- Intel Mac（`x86_64`），macOS 14.8.9，Xcode 16.2，macOS SDK 15.2。
- 最低部署目标仍为工程当前值 macOS 14.8；设计目标 12.3 尚未在工程中锁定。

## SDK availability（已从头文件确认）

`MacOSX15.2.sdk` 中 `FileProvider.framework/Headers/NSFileProviderDefines.h`：

```text
#define FILEPROVIDER_API_AVAILABILITY_V4_1 API_AVAILABLE(macos(12.3)) ...
```

`NSFileProviderPartialContentFetching` 标注为 `FILEPROVIDER_API_AVAILABILITY_V4_1`，即 **macOS 12.3+**，
与设计文档的假设一致。`NSFileProviderReplicatedExtension` 属于更早的 V3 系列（macOS 11+）。

## Extension target（已建立）

- Target：`FileProviderExtension`，product type `com.apple.product-type.app-extension`。
- Info.plist：
  - `NSExtensionPointIdentifier = com.apple.fileprovider-nonui`
  - `NSExtensionPrincipalClass = $(PRODUCT_MODULE_NAME).FileProviderExtensionPrincipal`
  - `NSExtensionFileProviderSupportsEnumeration = true`
- Entitlements：App Sandbox（App Group / Keychain Sharing 尚未配置）。
- 已嵌入主 App 的 `Contents/PlugIns/`，并随 App 签名。

## 构建结果（真实输出）

```bash
xcodebuild -project OrcaDrive.xcodeproj -scheme OrcaDrive -destination 'platform=macOS' build
# -> ** BUILD SUCCEEDED **

xcodebuild ... test -only-testing:orcadriveTests
# -> ** TEST SUCCEEDED **
```

嵌入验证：

```text
OrcaDrive.app/Contents/PlugIns/FileProviderExtension.appex
Identifier=com.fireinrian.orcadrive.FileProviderExtension
NSExtensionPointIdentifier => com.apple.fileprovider-nonui
```

## 未验证项

- Domain 的实际注册/移除、Finder 显示与读写（需要签名环境和真机交互）。
- App Group、Keychain Sharing 的 macOS entitlement 具体形式。
- Extension 与 XPC Telegram Agent 的连接（Agent 尚未实现）。
- macOS 12.3 上的运行验证。

## 2026-12-17 更新：共享容器与 Agent 接线

- App Group 标识：`GLQUWM84GD.com.fireinrian.orcadrive`
  （通过 `$(TeamIdentifierPrefix)com.fireinrian.orcadrive` 展开）。
  已确认出现在 App 的签名 entitlements（`codesign -d --entitlements`）以及
  appex / agent 的 Info.plist（`ORCAAppGroupIdentifier`）。
- `SharedContainer`：优先读 Info.plist，其次通过 `SecTask` 读取签名 entitlement；
  共享数据库位于 `<App Group>/Shared/app.sqlite`。
- `TelegramAgent.xpc` 已嵌入 `Contents/XPCServices/`；`AgentCore` 独占
  `TelegramRuntime` 与共享 `SQLiteIndexRepository`，提供 `fetchRange` 命令
  （XPC 单次数据上限 64 MiB，整文件传输需后续 FD handoff）。
- `AgentBackedContentService`：File Provider Extension 通过 XPC 读取范围内容。
- 本地索引 schema 升级到 v2（`spaces` 表），并有用真实 v1 数据库验证的向前迁移测试。
- XPC 协议本身通过匿名 `NSXPCListener` 进程内往返测试。

仍需要真机/签名环境验证：Extension 进程能否实际连接到嵌入的 XPC 服务、
App Group 容器在三个进程中是否可访问、Finder 中的真实读写。
