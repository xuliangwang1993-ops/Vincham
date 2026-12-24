# SoundTitle 文档索引

本页汇总 `docs/` 下的专题文档，并给出推荐阅读顺序。仓库入口请先看 [README.md](../README.md)。

## 文档总览

| 文档 | 主题 | 适用读者 | 状态 |
| --- | --- | --- | --- |
| [architecture-map.md](architecture-map.md) | 分层与数据流、目录/模块职责、当前实现状态速查与本地验证入口 | 所有新人、贡献者、评审者 | 生效中 |
| [product-core.md](product-core.md) | 产品核心功能清单：语音锁本体、Gate 认证中枢、用户端面板、平台现状与尚未闭环项 | 产品/新人/评审、跨端工程师 | 生效中 |
| [capture-bridge.md](capture-bridge.md) | 可信采集桥最小协议（v1）、Core 从 reject 改为 accept 的准入条件、失败错误码与审计映射；当前受信任入口仍 fail-closed | Core/原生/移动工程师、安全评审 | 设计稿 |
| [android-build.md](android-build.md) | Android NDK 环境、仅 arm64-v8a 的原因与限定、APK/AAB 构建及 ABI/Rust 核心校验；含发布签名与未实测限制 | Android/构建/CI 工程师 | 生效中 |
| [ios-widget.md](ios-widget.md) | iOS Runner、WidgetKit Extension、ControlWidget 的 target 结构、App Group、构建校验命令与 Linux 未验证项 | iOS/发布/CI 工程师 | 设计稿 |
| [key-backup.md](key-backup.md) | 32 字节 vault key 在 Android Keystore / iOS Keychain 的存放边界、换机/备份/丢失风险与重新绑定恢复流程；当前无导出或迁移 | 安全/运维/支持人员、需要换机的用户 | 已知限制 |
| [offline-upload-queue.md](offline-upload-queue.md) | Rust `SqliteUploadQueue` 的状态机、重试/分块/校验/清理，以及 FFI、App 和真实 StorageAdapter 尚未接入的限制 | Core/移动/后端工程师 | 已知限制 |
| [totp-security.md](totp-security.md) | 支持的 `otpauth://` URI 子集与拒绝输入、默认值与 RFC 6238 向量、AES-256-GCM/vault key 边界、重导入轮换、已用码不可重用、读码非本人授权及未完成项 | 安全评审、Core/移动工程师、QA | 生效中 |
| [worker-security.md](worker-security.md) | `audio-postprocess` Worker 的 RX CLI 安全约束、True Spectral 回调验签与防重放、持久存储边界；尚无真实二进制/云存储/生产接线 | Worker/后端/安全工程师 | 生效中 |

状态说明：

- **生效中**：描述当前代码/流程已实现或正在使用的事实与边界，文中的未完成项以文档内说明为准。
- **设计稿**：描述目标协议、接线结构或准入条件，其中部分能力尚未落地或尚未在目标平台实跑。
- **已知限制**：重点说明当前缺口、不可逆边界或尚未端到端接通的限制。

## 推荐阅读顺序

### 1. 新人

1. [README.md](../README.md)：项目定位、当前阶段（只读可看、授权 fail-closed）与常用命令。
2. [architecture-map.md](architecture-map.md)：先建立分层、调用链、目录职责与验证入口的整体地图。

### 2. 安全

1. [capture-bridge.md](capture-bridge.md)：理解为什么注册与 Gate 授权当前全部 fail-closed，以及原生可信桥的准入条件。
2. [totp-security.md](totp-security.md)：TOTP URI/算法、加密与 vault key 边界、读码状态机，以及“读码匹配不是本人授权”的边界。
3. [key-backup.md](key-backup.md)：vault key 的设备绑定、备份/换机风险与恢复流程。
4. [worker-security.md](worker-security.md)：后期处理 Worker 的命令执行、回调验签、防重放与存储边界。

### 3. 平台

1. [ios-widget.md](ios-widget.md)：iOS target、App Group 与 Widget/ControlWidget 接线，以及需在 macOS/Xcode 验证的项目。
2. [offline-upload-queue.md](offline-upload-queue.md)：上传队列的 Core 侧实现、状态机与移动端接入前的限制。

### 4. 构建

1. [android-build.md](android-build.md)：Android NDK/arm64-v8a 构建、APK/AAB 校验与当前限制。
2. 根 [README.md](../README.md) 的“构建与测试”一节：Rust、Flutter、Worker 与 CI 的总入口。
