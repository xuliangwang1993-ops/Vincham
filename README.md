# SoundTitle

SoundTitle 是一个**声纹语义锁**：用声纹特征、语义口令与一次性回声挑战决定是否向 Agent 授予 Gate 操作权限。

- **Rust Core**（`core/soundtitle-core`）：密钥状态机、Gate 决策、加密（AES-GCM / scrypt）、AEC3 / Echo Gate、SQLite 审计链、TOTP 保险库、上传队列与后期任务。
- **Flutter App**（`apps/mobile`）：只做展示与调用，通过 `flutter_rust_bridge`（FRB）生成绑定并经 `StBridge` 调用 Rust，不在 Dart 侧复制业务逻辑或伪造授权。
- **协议合同**（`contracts`）：7 份 JSON Schema（Gate/Challenge/Verification、上传、RX Worker、后处理、True Spectral）。

## 当前阶段：只读可看，授权仍 fail-closed

- Rust FFI 的可信入口当前全部拒绝：`start_enrollment`、`submit_enrollment_round`、`update_semantic_password`、`issue_gate_challenge`、`verify_gate` 返回 `PermissionDenied (1014)`，消息为 `ffi requires trusted capture and secure storage`，并追加 `outcome = "rejected"` 的审计事件（由 `ffi.rs` 中 `TRUSTED_CAPTURE_BRIDGE_REQUIRED = true` 控制）。
- 因此 **Gate 授权、注册流程与麦克风采集保持关闭**；这不是故障，而是等待平台可信采集桥就绪前的默认安全姿态。详见 [docs/capture-bridge.md](docs/capture-bridge.md)。
- 只读状态页已接真实 Rust 数据：
  - 首页 / Gate / Gate Readiness 读取 `getKeyStatus`、`getGateReadiness`（`transportReady=false`、`captureReady=false`），Challenge 按钮默认禁用并展示原因；密钥暂停/吊销走真实 FFI 并写审计。
  - 审计明细页读取 `getAuditTail`（分页 cursor）并支持只读 `exportAuditJsonl` 导出，展示本地时间、哈希前缀与加载失败原因。
  - TOTP 策略页读取 `getTotpPolicyStatus` 只读快照；TOTP 保险库与读码页经平台安全存储包裹密钥，但不打开 Gate、不授予生产授权。

## 目录地图

| 路径 | 内容 |
|---|---|
| `core/soundtitle-core/` | Rust Core crate（edition 2021，MSRV 1.88）。`src/`：`gate.rs`、`key_state.rs`、`audit.rs`、`crypto.rs`、`totp.rs`、`totp_vault.rs`、`audio.rs`、`aec3.rs`、`echo_gate.rs`、`upload_queue.rs`、`post_process.rs`、`ffi.rs`（FRB API）、`frb_generated.rs`、`error.rs`；`tests/` 集成测试。 |
| `apps/mobile/` | Flutter 应用。`lib/pages/`（Home、Gate、GateReadiness、Enroll、Recordings、PostProcess、Audit、Settings、Totp、TotpPolicy）、`lib/bridge/`（`st_bridge.dart` + 生成的 FRB 绑定）、`lib/design/`（主题与 design tokens）、`lib/components/`、`lib/platform/secure_key_channel.dart`、`lib/util/soundtitle_format.dart`；`android/`（Kotlin 服务/桌面小组件/快捷设置磁贴）、`ios/`（Runner、WidgetKit Extension、ControlWidget、AudioSessionAdapter）；`test/` 与 `tool/` 探针。 |
| `workers/audio-postprocess/` | Node.js >= 22.5 / TypeScript 后期处理 Worker：RX Worker、True Spectral 客户端、回调信封、SQLite 任务存储及测试。 |
| `contracts/` | 7 份 JSON Schema Draft 2020-12 协议合同。 |
| `docs/` | 专题文档：可信采集桥、Android 构建、Key 备份、iOS Widget，以及 [架构与目录地图](docs/architecture-map.md)。 |
| `ci/` | `android-core.sh`（交叉编译 arm64 受限 Rust Core 到 jniLibs）、`native-probe.sh`（原生探针/审计损坏检测）、`totp-probe.sh`（TOTP 保险库探针）。 |
| 根目录 | `Cargo.toml` workspace、`Cargo.lock`、`codemagic.yaml`（Android/iOS CI）、`SoundTitle_ARCHITECTURE.md`、`SoundTitle_ENGINEERING_ERRATA.md`。 |

更细的模块清单、调用链与入口说明见 [docs/architecture-map.md](docs/architecture-map.md)。

## 构建与测试

### Rust Core

```sh
cargo fmt --all -- --check
cargo check --workspace --all-features
cargo clippy --locked --workspace --all-targets --all-features -- -D warnings
cargo test --locked --workspace --all-features
```

### Flutter（静态检查 + 测试）

```sh
cd apps/mobile
flutter pub get
flutter analyze
flutter test
```

### Android Debug APK（arm64-only）

需先按 [docs/android-build.md](docs/android-build.md) 设置 `ANDROID_HOME`、`ANDROID_NDK_HOME`（默认 NDK `28.2.13676358`）与 `PATH`。

```sh
bash ci/android-core.sh
cd apps/mobile
flutter build apk --debug
```

`ci/android-core.sh` 只交叉编译 `aarch64-linux-android` 的 `libsoundtitle_core.so` 并写入 `jniLibs/arm64-v8a/`；应用固定 `abiFilters = ["arm64-v8a"]`，非 arm64 设备不在本阶段支持范围。

### 可选：后期处理 Worker

```sh
cd workers/audio-postprocess
npm ci
npm test
```

CI 定义在 `codemagic.yaml`（Android AAB 与 iOS IPA 工作流），另会跑格式、clippy、Rust/Flutter 测试与包内 `.so` / `.appex` 断言。

## 已知限制

- **Keychain / Android Keystore 未在真机验证**：`SecureKeyChannel` 的平台实现与密钥包裹流程仅有代码与探针覆盖；Android 尚未禁用系统备份/配置排除规则，迁移与恢复边界见 [docs/key-backup.md](docs/key-backup.md)。
- **iOS 未在 macOS 构建**：Linux 环境没有 `xcodebuild` / Swift 编译器，Swift 源码编译、签名、App Group、Widget Extension / ControlWidget 加载与 IPA 构建均待 macOS/CI 实跑；详见 [docs/ios-widget.md](docs/ios-widget.md)。
- **SQLite 审计链缺少外部回滚锚点**：本地哈希链与 `verifyAuditChain` 可发现记录篡改，但整库回滚到旧快照无法仅凭本地链识别；首页明确显示「外部回滚锚点未接入」。
- **MCP Bridge 未接入**：`GateReadiness.transportReady` 恒为 `false`，MCP / 本地 IPC / REST Webhook 三条 Agent 通道均显示「未接入」。
- **可信采集桥未接通**：Rust 侧受信任入口 fail-closed，Gate 与注册不可用直到原生采集桥、回声门与平台安全存储按合同接入；见 [docs/capture-bridge.md](docs/capture-bridge.md)。
- **iOS Rust 目标矩阵未完整验证**：CI 仅检查 `aarch64-apple-ios` 设备目标，模拟器目标仍待补测。

## 相关文档

- [docs/architecture-map.md](docs/architecture-map.md)：目录地图、模块职责、FFI 调用链与测试入口
- [docs/capture-bridge.md](docs/capture-bridge.md)：Trusted Capture Bridge Contract v1 与 fail-closed 准入条件
- [docs/android-build.md](docs/android-build.md)：Android NDK/arm64 构建与排障
- [docs/key-backup.md](docs/key-backup.md)：TOTP vault key 的备份/迁移风险与恢复流程
- [docs/ios-widget.md](docs/ios-widget.md)：iOS Widget Extension / ControlWidget 接线与本地验证清单
- [SoundTitle_ARCHITECTURE.md](SoundTitle_ARCHITECTURE.md)：原始架构设计与工单拆分
- [SoundTitle_ENGINEERING_ERRATA.md](SoundTitle_ENGINEERING_ERRATA.md)：工程勘误
