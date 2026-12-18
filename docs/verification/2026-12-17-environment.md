# 环境基线（2026-12-17）

> 对应 `TASKS.md` TDN-003 的可验证部分。完整 Intel/Apple Silicon CI 矩阵尚未建立。

| 项目 | 值 |
|---|---|
| 主机架构 | Intel `x86_64` |
| 系统 | macOS 14.8.9（23J631，Sonoma） |
| Xcode | 16.2（16C5032a） |
| macOS SDK | 15.2 |
| Swift | 6.0.3（swiftlang-6.0.3.1.10，clang-1600.0.30.1） |
| 工程 deployment target | 应用/扩展：14.8；`Domain` 包：macOS 12；`OrcaDriveCore` 包：macOS 12 |

## 已验证命令

```bash
sw_vers
uname -m
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
swift --version
```

可重复采集：`docs/scripts/collect-build-environment.sh`。

## 架构矩阵现状

| 任务 | Intel x86_64 | Apple Silicon arm64 |
|---|---|---|
| `swift test`（两个包） | 已通过 | 未验证 |
| App Debug build | 已通过 | 未验证（二进制架构依赖 TDLibFramework 双切片，已用 lipo 确认） |
| File Provider target build | 已通过 | 未验证 |
| TDLib binary slice | 已确认存在 | 已确认存在 |

CI 机器缺少真实 File Provider 环境时只能标记 build test，不能替代 Finder 集成测试。

## 已知环境问题：SwiftPM 增量构建产物不一致

多次出现“新类型找不到”“测试进程随机 SIGSEGV/SIGBUS”的情况，执行：

```bash
(cd Packages/OrcaDriveCore && swift package clean)
```

后恢复正常。遇到无法解释的编译或运行时错误时，先做一次干净构建再排查代码。
