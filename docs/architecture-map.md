# 架构与目录地图

本文是 [README.md](../README.md) 的展开版：按目录说明 SoundTitle 现物职责、核心调用链与验证入口。所有描述以当前仓库代码为准。

## 1. 分层与数据流

```text
Flutter Pages / Components
        │  只展示、不判授权、不生成声纹/口令/token
        ▼
lib/bridge/st_bridge.dart  ──►  lib/bridge/generated/*（FRB 2.11.1 生成）
        │  flutter_rust_bridge
        ▼
core/soundtitle-core/src/ffi.rs
        │  TRUSTED_CAPTURE_BRIDGE_REQUIRED = true（当前）
        ├─ 受信任入口：start_enrollment / submit_enrollment_round /
        │  update_semantic_password / issue_gate_challenge / verify_gate
        │  → reject_ffi_operation()：PermissionDenied(1014) + 审计 rejected 事件
        ├─ 只读/生命周期入口：get_key_status / suspend_key / revoke_key /
        │  get_gate_readiness / verify_audit_chain / get_audit_tail /
        │  export_audit_jsonl / get_totp_policy_status / TOTP vault API
        ▼
SoundTitleGate / KeyStateMachine / AuditChain / TotpVault / UploadQueue / PostProcess
        ▼
SQLite 审计库、TOTP 库、上传任务存储（PathProvider 指定的本地目录）
```

关键原则：

- `apps/mobile/lib/bridge/generated/` 是生成物，不手改；重新生成需同步 Rust `frb_generated.rs`。
- 受信任入口的解锁只能由 Rust 编译期/平台注入的可信采集桥决定；UI 构造参数、环境变量、假向量或假 readiness 都不能绕过。
- 审计只记录元数据与 `payload_sha256`/事件哈希，不保存原始音频、声纹向量、语义口令或 token。
- `lib/util/soundtitle_format.dart` 是纯 Dart 文案/时间/边界校验，不依赖 Flutter plugin。

## 2. 目录与模块职责

### `core/soundtitle-core/`

| 文件 | 职责 |
|---|---|
| `src/lib.rs` | 模块导出与对外类型入口 |
| `src/ffi.rs` | FRB 暴露的 API、全局 Core 状态初始化、当前 fail-closed 拒绝逻辑 |
| `src/frb_generated.rs` | FRB 生成的 Rust 绑定层 |
| `src/key_state.rs` | `KeyState`（红/绿/暂停/吊销/未登记）与生命周期转换 |
| `src/gate.rs` | `SoundTitleGate`、GateReadiness、Challenge/Token/Decision 状态机 |
| `src/audit.rs` | SQLite 审计链、哈希链接、分页 tail 与只读 JSONL 导出 |
| `src/crypto.rs` | AES-GCM、scrypt、哈希/编码等密码学封装 |
| `src/error.rs` | `SoundTitleError`、错误码与可重试标记 |
| `src/audio.rs` / `aec3.rs` / `echo_gate.rs` | 音频帧约定、AEC3 集成与回声门判定 |
| `src/totp.rs` / `totp_vault.rs` | TOTP 策略快照与加密保险库（账号导入/列表/读码/听觉读码/删除） |
| `src/upload_queue.rs` | 上传任务队列与状态 |
| `src/post_process.rs` | 后期处理任务提交与合同类型 |
| `tests/` | Rust 集成测试（审计链、Gate、TOTP、上传/后期等） |

### `apps/mobile/`

| 路径 | 职责 |
|---|---|
| `lib/main.dart` / `lib/app.dart` | 应用入口、Rust Core 初始化、路由表（`/enroll`、`/gate`、`/gate-readiness`、`/recordings`、`/post-process`、`/audit`、`/settings`、`/totp`、`/totp-policy`） |
| `lib/bridge/st_bridge.dart` | Dart 侧唯一桥接门面：初始化、密钥生命周期、注册/Gate、审计、TOTP、上传/后期 |
| `lib/bridge/generated/` | FRB 生成的 Dart 类型与绑定（`ffi.dart`、`gate.dart`、`key_state.dart`、`audit.dart`、`totp_vault.dart`、`upload_queue.dart`、`post_process.dart`、`echo_gate.dart`、`error.dart`） |
| `lib/pages/home_page.dart` | 首页：钥匙状态、注册进度、审计链状态与主操作入口 |
| `lib/pages/gate_page.dart` | Gate 页：真实 readiness、Challenge 按钮禁用原因、通道状态（MCP / IPC / Webhook 未接入） |
| `lib/pages/gate_readiness_page.dart` | 只读 readiness 明细页 |
| `lib/pages/enroll_page.dart` | 注册入口页（受可信采集桥 fail-closed 约束） |
| `lib/pages/recordings_page.dart` / `post_process_page.dart` | 录音与后期处理页面 |
| `lib/pages/audit_page.dart` | 只读审计明细：`getAuditTail` 分页、cursor 加载更多、本地时间/哈希前缀、`exportAuditJsonl` 导出 |
| `lib/pages/settings_page.dart` | 设置与各只读页入口 |
| `lib/pages/totp_page.dart` / `totp_policy_page.dart` | TOTP 保险库操作与只读策略快照 |
| `lib/design/` | `soundtitle_tokens.dart`（颜色/间距/字号 token）与主题 |
| `lib/components/` | 钥匙徽章、进度计等可复用组件 |
| `lib/platform/secure_key_channel.dart` | 通过 MethodChannel 读取平台包裹的 32 字节 vault key |
| `lib/util/soundtitle_format.dart` | 纯 Dart 展示/判定辅助：状态标签、按钮原因、时间格式化、limit 边界、TOTP 提示 |
| `test/` | `widget_test.dart`（页面行为）+ `soundtitle_unit_test.dart`（纯 Dart 单测） |
| `tool/` | `native_probe.dart`、`totp_probe.dart`，供 `ci/` 探针脚本加载本地 `.so` 验证核心 |
| `android/` | Kotlin：`MainActivity`（含 Android Keystore）、`AudioService`、`SoundTitleWidget`/`SoundTitleTileService`（桌面小组件与快捷磁贴）；固定 arm64 ABI |
| `ios/` | `Runner`、`Audio/AudioSessionAdapter.swift`（音频会话）、`Widgets/SoundTitleWidgetExtension`（WidgetKit）、`Shortcuts/ControlWidget.swift`（App Intents / ControlWidget）、App Group 配置 |
| `ios/Runner/AppDelegate.swift` | 平台侧 Keychain 生成/读取 vault key 等通道实现 |

### 其他顶层目录

| 路径 | 职责 |
|---|---|
| `contracts/` | 7 份 JSON Schema：`gate-challenge-v1`、`gate-decision-v1`、`gate-verification-v1`、`upload-v1`、`rx-worker-v1`、`post-process-provider-v1`、`true-spectral-v1` |
| `workers/audio-postprocess/` | TypeScript Worker：`rx_worker.ts`、`true_spectral_client.ts`、`callback_envelope.ts`、`sqlite_stores.ts`、`worker_job_store.ts` |
| `docs/` | 四份专题文档（见 README 链接）与本文 |
| `ci/` | `android-core.sh`（arm64 交叉编译并校验 `.so` 符号/页大小/ABI）、`native-probe.sh`（初始化/重启/错误设备/审计损坏探针）、`totp-probe.sh`（TOTP 加解密/错键/错设备/删除/损坏探针） |
| 根目录 | Cargo workspace、`codemagic.yaml`、`SoundTitle_ARCHITECTURE.md`、`SoundTitle_ENGINEERING_ERRATA.md` |

## 3. 当前实现状态速查

- **已接真实数据**：首页钥匙/审计状态、Gate readiness、审计分页与 JSONL 导出、TOTP 策略页、密钥暂停/吊销写审计、TOTP 保险库 CRUD/读码。
- **仍 fail-closed**：开始注册、提交注册轮次、更新语义口令、申请 Challenge、执行 Gate 验证、麦克风采集授权。
- **仍待接入**：原生可信采集桥（capture/transport readiness）、MCP / IPC / REST Webhook 通道、SQLite 外部回滚锚点。
- **未真机/未 macOS 验证**：Keychain/Keystore 端到端、Android 备份排除策略、iOS Swift 编译/签名/App Group/Widget 加载。

## 4. 本地验证入口

```sh
# Rust
cargo fmt --all -- --check
cargo check --workspace --all-features
cargo clippy --locked --workspace --all-targets --all-features -- -D warnings
cargo test --locked --workspace --all-features

# Flutter
cd apps/mobile
flutter analyze
flutter test

# 核心探针（Linux，无麦克风授权）
bash ci/native-probe.sh
bash ci/totp-probe.sh

# Android arm64 Core + Debug APK
bash ci/android-core.sh
cd apps/mobile && flutter build apk --debug

# 后期 Worker
cd workers/audio-postprocess && npm ci && npm test
```
