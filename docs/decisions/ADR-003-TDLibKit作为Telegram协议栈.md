# ADR-003：使用 TDLib / TDLibKit，不自行实现 MTProto

- 状态：Accepted with validation gate
- 日期：2026-12-16

## 背景

Telegram 协议包含授权、密钥交换、消息更新、文件引用、限流与加密等大量容易出错的逻辑。自行实现 MTProto 维护成本和安全风险过高。

## 决策

优先通过 TDLibKit Swift wrapper 调用 TDLib。TDLib 底层 C++；“纯 Swift”定义为应用自有业务/UI/扩展代码使用 Swift，而不是要求所有传递依赖均为 Swift。

## 约束

- 单一 `TelegramRuntime` 管理 `TDLibClientManager` 生命周期与接收循环。
- 固定依赖版本并审查二进制包含 Intel/Apple Silicon slice。
- TDLibKit 的 generated upload 与 partial download API 必须先做 Spike。
- GramJS session 不能假定可导入 TDLib；需要重新授权。

## 后果

明显减少协议开发工作；引入较大的预编译二进制和 C++ 运行时依赖。
