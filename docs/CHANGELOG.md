# Changelog

## 未发布

- 决定不实现 macFUSE，仅使用 Apple File Provider（ADR-006），并移除相关代码与设置项。
- 相关文档已加“不实现声明”。


## 1.0.0 — 2026-12-16

- 建立 Native Swift macOS 移植设计基线。
- 明确 SwiftUI/AppKit、TDLibKit/TDLib、File Provider 主路线和 macFUSE 可选路线。
- 新增产品需求、架构、Telegram 接入、旧协议兼容、File Provider、传输、同步、加密、缓存、UI、测试、发布、风险和许可专题文档。
- 新增 AGENTS.md、任务 Backlog、ADR、Swift contract scaffold、AI 启动提示词、来源索引、贡献与安全模板。
- 明确尚需真实 Xcode/Intel Mac/Telegram 测试的技术 Spike 和旧源码审计事项。
