# SoundTitle 产品核心功能清单

> 说明：本文以当前仓库代码为准，不把规范、字段或未接线能力写成已完成。
> 状态口径：**已实现** = 仓库内有实际代码与入口（可能仍受 fail-closed 约束，详见说明）；**只有规范** = 只有文档/字段/校验/契约，没有可运行的执行实现；**未实现** = 尚未落地。

## 一句话定位

SoundTitle 声纹锁定位为**系统级认证中枢**：用语音控制多个 agent 的麦克风与认证。

## 核心功能 4 块

### 1. 语音锁本体

**整体状态：已实现（核心与只读能力可用；受信任 FFI 入口当前按 fail-closed 拒绝注册、语义密码写入与 Gate 挑战/验证）**

| 能力 | 状态 | 说明 | 对应文件 |
| --- | --- | --- | --- |
| 声纹注册 5 轮 | 已实现（Core；FFI 仍 fail-closed） | `core/soundtitle-core/src/key_state.rs` 固定 `REQUIRED_ROUNDS = 5`，`core/soundtitle-core/src/gate.rs` 有注册轮次与声纹加密逻辑及测试；但 `core/soundtitle-core/src/ffi.rs` 的 `start_enrollment` / `submit_enrollment_round` 当前直接 reject，App 注册入口暂不可用。 | `core/soundtitle-core/src/key_state.rs`、`core/soundtitle-core/src/gate.rs`、`core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/pages/enroll_page.dart`、`core/soundtitle-core/tests/key_state_tests.rs` |
| 红/绿钥匙 | 已实现（核心状态机 + 首页展示） | 红钥匙受限、绿钥匙激活与暂停/吊销状态机已实现；首页读取真实 `getKeyStatus` 并显示徽标。TOTP 策略页的“红钥匙需要生物识别 / 绿钥匙需要声纹”目前只是只读策略常量，不是实时执行的生物识别/声纹校验。 | `core/soundtitle-core/src/key_state.rs`、`apps/mobile/lib/pages/home_page.dart`、`apps/mobile/lib/components/st_key_badge.dart`、`apps/mobile/lib/pages/totp_policy_page.dart` |
| 语义密码 | 已实现（Core；App 修改入口未接通） | `core/soundtitle-core/src/gate.rs` 有 `update_semantic_password` 哈希与审计记录；`core/soundtitle-core/src/ffi.rs` 的 `update_semantic_password` 当前仍 fail-closed，设置页只显示“修改功能等待可信系统验证接通”。 | `core/soundtitle-core/src/gate.rs`、`core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/pages/settings_page.dart` |
| 暂停/吊销 | 已实现 | 首页可确认暂停或吊销钥匙，调用真实 FFI 写审计事件；暂停/吊销后授权入口关闭。 | `core/soundtitle-core/src/ffi.rs`、`core/soundtitle-core/src/gate.rs`、`apps/mobile/lib/pages/home_page.dart` |
| 审计链（SHA-256、只读导出 JSONL） | 已实现 | SQLite 哈希链、链校验、分页 tail 与只读 JSONL 导出已实现；审计页可查看明细与导出。当前没有外部回滚锚点。 | `core/soundtitle-core/src/audit.rs`、`core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/pages/audit_page.dart`、`core/soundtitle-core/tests/audit_tests.rs`、`core/soundtitle-core/tests/ffi_audit_export.rs` |
| TOTP 仓库（`core/soundtitle-core/src/totp.rs` / `core/soundtitle-core/src/totp_vault.rs`） | 已实现 | 支持 `otpauth://totp/` 导入、账号列表、出码、逐位读码/语音读码、删除与重导入轮换；账号密钥用 AES-256-GCM 加密保存，已用码重启后仍不可重用。当前不支持相机扫码。 | `core/soundtitle-core/src/totp.rs`、`core/soundtitle-core/src/totp_vault.rs`、`core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/pages/totp_page.dart`、`apps/mobile/lib/pages/totp_policy_page.dart`、`apps/mobile/lib/platform/secure_key_channel.dart`、`core/soundtitle-core/tests/totp_tests.rs`、`core/soundtitle-core/tests/totp_vault_tests.rs` |

### 2. Gate 认证中枢

**整体状态：已实现（内存注册表、3 个工具定义、Rust Gate 状态机）与只有规范（麦克风交接、语音强控制）并存；MCP 传输层尚未闭环。**

| 能力 | 状态 | 说明 | 对应文件 |
| --- | --- | --- | --- |
| MCP hub（`core/soundtitle-core/src/mcp_hub.rs`：`McpHub` 注册表 + 3 个工具） | 已实现（进程内注册表与工具定义） | `McpHub` 支持 agent 注册/注销/上下线/列表；提供 3 个工具定义：`soundtitle_gate_request`、`soundtitle_gate_verify`、`soundtitle_voice_status`。模块明确是纯 bookkeeping，不含网络或 stdio/HTTP 传输。 | `core/soundtitle-core/src/mcp_hub.rs`、`core/soundtitle-core/src/ffi.rs`、`core/soundtitle-core/tests/mcp_hub_tests.rs`、`apps/mobile/lib/bridge/st_bridge.dart` |
| Gate 挑战/验证（`core/soundtitle-core/src/gate.rs`） | 已实现（Rust Core；FFI 仍 fail-closed） | `GateChallengeRequest` / `GateChallenge` / `GateVerificationRequest` / `GateDecision`、`AgentGate::issue_challenge` / `verify_and_issue`、30 秒挑战 TTL、60 秒 HMAC-SHA256 token、重放/过期/密钥状态校验均在 Core 实现并有测试；当前 `core/soundtitle-core/src/ffi.rs` 的 `issue_gate_challenge` / `verify_gate` 直接 reject。 | `core/soundtitle-core/src/gate.rs`、`core/soundtitle-core/src/ffi.rs`、`core/soundtitle-core/tests/gate_tests.rs` |
| 麦克风交接规范（`docs/gate-mic-handoff.md`，`mic_handoff` 字段） | 只有规范 | 文档定义 agent → 声纹锁 → agent 的交麦/还麦规则；`GateChallengeRequest.mic_handoff`、`McpAgentRegistration.mic_handoff` 与 JSON Schema 已有字段，但仓库内没有实际交麦/还麦执行代码。 | `docs/gate-mic-handoff.md`、`core/soundtitle-core/src/gate.rs`、`core/soundtitle-core/src/mcp_hub.rs`、`contracts/gate-challenge-v1.schema.json` |
| 语音强控制（`voice_control`: `raise_to_front` / `handoff_to_background`） | 只有规范（字段/枚举校验已有） | 文档与契约声明两类语音指令，`McpAgentRegistration.voice_control` 会校验并只接受这两个值，Gate 页可显示 agent 的 `mic_handoff` 信息；没有真正“拉到前台”或“把麦交给后台”的执行实现。 | `docs/gate-mic-handoff.md`、`core/soundtitle-core/src/mcp_hub.rs`、`contracts/gate-challenge-v1.schema.json`、`apps/mobile/lib/pages/gate_page.dart` |

### 3. 用户端面板

**整体状态：已实现**

| 能力 | 状态 | 说明 | 对应文件 |
| --- | --- | --- | --- |
| 钥匙状态 | 已实现 | 首页展示红/绿/暂停/吊销等钥匙状态、注册进度与审计状态，支持暂停/吊销确认并展示禁用原因。 | `apps/mobile/lib/pages/home_page.dart`、`apps/mobile/lib/app.dart`、`apps/mobile/lib/bridge/st_bridge.dart` |
| agent 列表（GatePage `agents`，数据来自 `StBridge.mcpListAgents`） | 已实现（依赖内存注册表，当前无真实传输接入） | `apps/mobile/lib/app.dart` 启动后调用 `StBridge.mcpListAgents()`，映射为 `GateAgentInfo` 传给 `GatePage`；页面展示 agent、transport、在线状态与可交麦标记，为空时显示空态。 | `apps/mobile/lib/app.dart`、`apps/mobile/lib/pages/gate_page.dart`、`apps/mobile/lib/bridge/st_bridge.dart`、`core/soundtitle-core/src/mcp_hub.rs` |
| 审计明细 | 已实现 | 读取 `getAuditTail` 分页明细，支持 JSONL 导出、错误与空态展示。 | `apps/mobile/lib/pages/audit_page.dart`、`apps/mobile/lib/bridge/st_bridge.dart`、`core/soundtitle-core/src/audit.rs` |
| TOTP 出码/读码 | 已实现 | 账号列表、当前验证码倒计时与到期自动刷新、逐位读码状态机、语音读码按钮、删除与粘贴 `otpauth://` 导入。 | `apps/mobile/lib/pages/totp_page.dart`、`apps/mobile/lib/platform/voice_digits_channel.dart`、`core/soundtitle-core/src/totp.rs`、`core/soundtitle-core/src/totp_vault.rs` |
| 设置 | 已实现 | 设置页展示隐私说明、麦克风权限/语义密码说明，以及 TOTP 策略、审计链、账号登录等入口；密钥与备份保持只读。 | `apps/mobile/lib/pages/settings_page.dart`、`apps/mobile/lib/pages/account_login_page.dart` |

### 4. 平台

**整体状态：已实现（本地代码/离线能力已有；部分启动路径仍 fail-closed，iOS 与真机验证受限）**

| 能力 | 状态 | 说明 | 对应文件 |
| --- | --- | --- | --- |
| Android 前台服务 `AudioService` + `AudioFocus` | 已实现（代码；当前启动被 fail-closed 提前拦截） | Manifest 声明 `foregroundServiceType="microphone"`；`AudioService` 实现通知渠道、`startForeground`、`AudioFocus` 请求与释放、音频路由与回声消除器挂接。但 `onStartCommand` 当前在启动前因未接入可信一次性 Rust token 直接 `failAndStop`，并发事件处理保留为后续接线代码。 | `apps/mobile/android/app/src/main/kotlin/com/soundtitle/soundtitle/AudioService.kt`、`apps/mobile/android/app/src/main/kotlin/com/soundtitle/soundtitle/MainActivity.kt`、`apps/mobile/android/app/src/main/AndroidManifest.xml` |
| Android Vosk 离线语音 | 已实现 | `VoiceDigits` 使用 Vosk 小中文模型离线识别中文数字并转为数字串；`MainActivity` 暴露 `listenDigits` 方法通道，Flutter `VoiceDigitsChannel` 与 TOTP 读码页按钮接入。 | `apps/mobile/android/app/src/main/kotlin/com/soundtitle/soundtitle/VoiceDigits.kt`、`apps/mobile/android/app/src/main/kotlin/com/soundtitle/soundtitle/MainActivity.kt`、`apps/mobile/android/app/src/main/assets/vosk-cn.zip`、`apps/mobile/lib/platform/voice_digits_channel.dart`、`apps/mobile/lib/pages/totp_page.dart` |
| iOS 原生 WKWebView 壳 `apps/ios-shell` | 已实现 | 独立 UIKit + WKWebView 壳加载打包的 `apps/ios-shell/www/index.html` 控制面板预览；项目清单声明 Swift 源码、资源、权限说明与签名配置。 | `apps/ios-shell/project.yaml`、`apps/ios-shell/src/main.swift`、`apps/ios-shell/www/index.html` |
| iOS `SFSpeechRecognizer` 离线语音 | 已实现（需真机中文听写模型） | `VoiceDigitsRecognizer` 使用 `SFSpeechRecognizer` 并开启 `requiresOnDeviceRecognition = true`；通过 WKWebView 脚本消息把识别出的数字返回页面。 | `apps/ios-shell/src/voice.swift`、`apps/ios-shell/src/main.swift`、`apps/ios-shell/project.yaml` |
| iOS 账号登录 | 已实现 | `AccountLoginViewController` 用 WKWebView 打开 SoundTitle 公开账号门户，读取会话后只保存 subject/email 身份；壳导航栏显示登录状态。Flutter 侧另有账号登录页与身份存储。 | `apps/ios-shell/src/account.swift`、`apps/ios-shell/src/main.swift`、`apps/ios-shell/www/index.html`、`apps/mobile/lib/pages/account_login_page.dart`、`apps/mobile/lib/account/account_identity.dart` |

## 尚未闭环

| 项目 | 状态 | 说明 | 对应文件 |
| --- | --- | --- | --- |
| MCP 传输层（stdio/HTTP） | 进行中 | `core/soundtitle-core/src/mcp_hub.rs` 目前只有进程内注册表与工具定义，明确不含网络/传输；仓库中没有 stdio/HTTP MCP 传输实现，Gate 页的 agent 列表来自当前进程内注册表。 | `core/soundtitle-core/src/mcp_hub.rs`、`core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/app.dart`、`apps/mobile/lib/pages/gate_page.dart` |
| 麦克风交接的真实现（交麦/还麦代码） | 只有规范 | `docs/gate-mic-handoff.md` 已写清交麦、接麦、还麦及失败归还流程，字段 `mic_handoff` 已在 Gate 与 MCP 注册结构及契约中定义；仓库内尚无真正停麦、抢麦、回填、还麦的执行代码。 | `docs/gate-mic-handoff.md`、`core/soundtitle-core/src/gate.rs`、`core/soundtitle-core/src/mcp_hub.rs`、`contracts/gate-challenge-v1.schema.json` |
| iOS Gate 能力受限（后台 `UIBackgroundModes: audio`，不能盖在别的 App 上） | 已知限制 | iOS 不允许像 Android 悬浮窗那样盖在其他 App 之上；后台保持音频依赖 `UIBackgroundModes: audio`，交接入口通常需通知/Live Activity 提示用户点开声纹锁。Flutter iOS 的 `Info.plist` 已声明后台音频模式。 | `docs/gate-mic-handoff.md`、`apps/mobile/ios/Runner/Info.plist`、`apps/ios-shell/project.yaml` |
