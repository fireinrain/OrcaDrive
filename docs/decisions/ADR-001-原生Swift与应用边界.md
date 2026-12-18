# ADR-001：采用原生 Swift + SwiftUI/AppKit

- 状态：Accepted（设计决策；工程验证仍需执行）
- 日期：2026-12-16

## 背景

目标平台只有 macOS，产品核心是 Finder 集成、文件协调、扩展生命周期、Keychain、菜单栏和原生文件访问。Wails 3 会引入 Go/WebView 与原生桥接层，不能带来足够的跨平台收益。

## 决策

采用 Swift 6 + SwiftUI + AppKit。业务核心使用 Swift Package 模块化。主 UI、File Provider Extension、可能的 TelegramAgent 为独立 target/process。

## 后果

优点：系统 API 直连、UI 一致性好、系统集成自然。缺点：仅 macOS；Extension/App 生命周期复杂；TDLib 仍带入 C++ 二进制。

## 验证条件

Xcode target、Intel/Apple Silicon build、File Provider extension 注册、App Group 权限和进程间 IPC 均需 Spike 验证。
