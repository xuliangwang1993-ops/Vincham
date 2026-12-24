# Test matrix（2026-12-24 本地实测）

来源：仓库 `main` 在 Vultr 上的 `cargo test --locked --workspace` 与 `cd apps/mobile && flutter analyze && flutter test` 实际结果。`ci/status.sh` 会重新跑一遍并输出 PASS/FAIL。

## Rust（core/soundtitle-core）

| 测试文件 | 覆盖 | 数量 |
|---|---|---|
| tests/aec3_tests.rs | WebRTC AEC3 适配（渲染/采集帧、并发、非法采样） | 8 |
| tests/audit_tests.rs | SHA-256 审计链内存/SQLite、篡改/插入/删除/重排、tail 分页 | 16 |
| tests/contract_smoke.rs | 协议字段序列化、key suspend/revoke FFI 终态 | 2 |
| tests/crypto_tests.rs | AES-256-GCM + scrypt（AAD、盐、错误脱敏） | 7 |
| tests/echo_gate_tests.rs | Echo Gate 帧分类策略 | 10 |
| tests/ffi_persistence.rs | 初始化写私有 SQLite 审计链、权限 0600 | 1 |
| tests/ffi_audit_export.rs | export_audit_jsonl 只读、不泄漏 secret、链连续 | 1 |
| tests/ffi_audit_export_extra.rs | 未初始化/篡改链导出拒绝 | 1 |
| tests/ffi_trusted_capture_contract.rs | 受信任 FFI 入口 fail-closed、不泄漏向量 | 1 |
| tests/gate_tests.rs | Challenge/Verification/Token、红绿钥匙限制、重放/过期 | 15 |
| tests/key_state_tests.rs | 5 轮升级、非法轮次、状态机 | 6 |
| tests/totp_tests.rs | RFC 6238 向量、otpauth URI、读码状态机 | 9 |
| tests/totp_vault_tests.rs | 加密 TOTP 仓库、重启、防重用、错误密钥 | 7 |
| tests/totp_policy_tests.rs | TotpPolicyStatus 只读常量与 FFI | 3 |
| tests/upload_queue_tests.rs | SQLite 上传队列、断点、重试、校验、清理 | 11 |
| src/lib.rs 单元测试 | 时钟 trait | 1 |

合计约 99 项 Rust 测试（以 `ci/status.sh` 输出为准）。

## Flutter（apps/mobile/test）

| 文件 | 覆盖 | 数量 |
|---|---|---|
| test/widget_test.dart | 首页五状态、生命周期确认、Gate 页、Gate readiness、审计页/导出、TOTP 策略、TOTP 读码刷新、设置路由、Enroll 页 | ~49 |
| test/ui_snapshot_test.dart | 关键页面结构快照（Home 多状态、Totp、Audit、GateReadiness） | ~4 |
| test/soundtitle_unit_test.dart | 纯 Dart 显示辅助（标签、时间格式、按钮原因、限值） | ~12 |

合计 60+ 项（以 `flutter test` 末尾 `+N` 为准）。

## Worker（workers/audio-postprocess）

- `npm test`：34 项（RX worker、True Spectral client、SQLite stores、只读状态契约）。
- `npm run typecheck`：通过。

## 未覆盖 / 只能真机或 macOS 验证

- Android 原生（MainActivity/AudioService/TileService）无 JVM 单测（private 方法，无 junit 依赖）。
- Android Keystore / iOS Keychain 真机路径未验证。
- iOS（Widget Extension、ControlWidget、AVAudioSession）需 macOS + Xcode 构建。
- 真实音频采集、AEC3 真机回声效果、真实 RX CLI、真实云存储 adapter 均未接。
