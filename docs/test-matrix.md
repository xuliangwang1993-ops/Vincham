# 测试矩阵与覆盖现状

本文档记录 `ci/status.sh` 的检查范围、当前仓库各测试文件的数量与覆盖内容（基于 2026-12-24 在 Vultr 上 `PATH="$HOME/.local/bin:$PATH" ./ci/status.sh` 的实测结果），以及当前未覆盖的模块。

## 1. 一键健康检查（`ci/status.sh`）

```sh
PATH="$HOME/.local/bin:$PATH" ./ci/status.sh
```

脚本基于 `cd "$(dirname "$0")/.."` 定位仓库根目录，不写死路径；依次执行以下检查并打印 `[PASS]` / `[FAIL]` / `[SKIP]`，任一执行项失败则返回退出码 `1`：

| 检查项 | 命令 | Vultr 实测状态 | 结果摘要 |
| --- | --- | --- | --- |
| Rust 格式检查 | `cargo fmt --all -- --check` | `PASS` | 无格式差异 |
| Rust 工作区测试 | `cargo test --locked --workspace` | `PASS` | `suites=18, passed=100, failed=0` |
| Flutter 静态分析 | `cd apps/mobile && flutter analyze` | `PASS` | `No issues found!` |
| Flutter 测试 | `cd apps/mobile && flutter test` | `PASS` | `+60: All tests passed!` |
| Worker 测试 | `cd workers/audio-postprocess && npm test` | `SKIP` | `workers/audio-postprocess/node_modules` 不存在 |

> 提示：`webrtc-audio-processing-sys` 的 host-only 编译依赖 `meson` 与 `ninja`（Vultr 上位于 `~/.local/bin`），运行前需将其加入 `PATH`。

## 2. Rust Core（`core/soundtitle-core`，实测 18 个套件 / 100 通过）

| 测试套件 / 文件 | 实测通过数 | 覆盖内容 |
| --- | --- | --- |
| `src/lib.rs`（unit tests） | 1 | `ManualClock` 与 `SystemClock` 实现 `GateClock` |
| `tests/aec3_tests.rs` | 8 | AEC3 初始化、帧长/非有限值校验、渲染/采集顺序、并发序列化、不泄漏原始音频 |
| `tests/audit_tests.rs` | 16 | 审计链增删改/重排/哈希篡改检测、JSONL 导出、SQLite 持久化、私有路径校验、`audit_tail` 反向分页 |
| `tests/contract_smoke.rs` | 2 | `GateChallengeRequest` 序列化契约、FFI suspend/revoke 终态语义 |
| `tests/crypto_tests.rs` | 7 | AES-256-GCM 加解密、AAD/密文篡改拒绝、空输入拒绝、语义密码加盐与校验、错误脱敏 |
| `tests/echo_gate_tests.rs` | 10 | 回声门控分类、阈值、异常帧/重复时间戳/会话不匹配拒绝、并发单次分类、Debug 脱敏 |
| `tests/ffi_audit_export.rs` | 1 | FFI `export_audit_jsonl` 只读导出与不泄漏敏感信息 |
| `tests/ffi_audit_export_extra.rs` | 1 | FFI `export_audit_jsonl` 未初始化链与篡改场景 |
| `tests/ffi_audit_tail.rs` | 1 | FFI `get_audit_tail` 只读反向分页 |
| `tests/ffi_persistence.rs` | 1 | FFI 初始化写入私有持久化审计链 |
| `tests/ffi_trusted_capture_contract.rs` | 1 | 可信采集入口 fail-closed 且不泄漏原始向量 |
| `tests/gate_tests.rs` | 15 | Gate 挑战/过期/重放、红绿钥匙权限分级、五轮注册、HMAC 令牌单次消费与吊销、错误语义密码/声纹拒绝 |
| `tests/key_state_tests.rs` | 6 | 钥匙生命周期、首日红钥匙激活、五轮升级绿钥匙、跳过/重复/缺失轮次拒绝 |
| `tests/totp_policy_tests.rs` | 3 | TOTP 策略常量、序列化契约、FFI 状态读取（不授予授权） |
| `tests/totp_tests.rs` | 9 | RFC 6238 向量、URI 解析、滚动过期、单次完成、错位重置、Debug 脱敏 |
| `tests/totp_vault_tests.rs` | 7 | SQLite 加密存储与重开、私有权限与路径校验、错钥/换装/换表拒绝、已用码防重放 |
| `tests/upload_queue_tests.rs` | 11 | 幂等入队、状态机与单调偏移、分块续传、指数退避、本地+远端 SHA-256 与元数据校验、仅清理已完成且已验证源文件 |
| `doc-tests (soundtitle_core)` | 0 | 无文档测试 |

## 3. Flutter 移动端（`apps/mobile/test`，实测 60 通过）

| 测试文件 | 静态用例数 | 覆盖内容 |
| --- | --- | --- |
| `apps/mobile/test/soundtitle_unit_test.dart` | 13 | 纯 Dart 显示辅助函数与钥匙状态文案映射 |
| `apps/mobile/test/ui_snapshot_test.dart` | 10 | HomePage、AuditPage、RecordingsPage、PostProcessPage 等页面状态快照 |
| `apps/mobile/test/widget_test.dart` | 37 | TOTP、Gate、Enroll、Audit（含导出与分页）、Settings（含只读密钥备份说明）、窄屏溢出与生命周期确认 |

## 4. Worker（`workers/audio-postprocess/test`，静态 34 用例，当前 SKIP）

因 `workers/audio-postprocess/node_modules` 未安装，`ci/status.sh` 跳过执行 `npm test`；以下为源码中静态统计的用例数（不含测试辅助文件 `fakes.ts`）：

| 测试文件 | 静态用例数 | 覆盖内容 |
| --- | --- | --- |
| `workers/audio-postprocess/test/callback_envelope.test.ts` | 8 | 回调信封结构、时间窗、HMAC-SHA256 验签与重放防护 |
| `workers/audio-postprocess/test/rx_worker.test.ts` | 11 | RX CLI 操作白名单、无 shell 执行、路径/符号链接拒绝、超时与并发限制 |
| `workers/audio-postprocess/test/sqlite_stores.test.ts` | 4 | SQLite 持久化 store 与私有权限/事务行为 |
| `workers/audio-postprocess/test/true_spectral_client.test.ts` | 7 | True Spectral 客户端请求、密钥注入与状态轮询 |
| `workers/audio-postprocess/test/true_spectral_hardening.test.ts` | 4 | 硬化边界、非法配置与非持久化 store 拒绝 |

## 5. 当前未覆盖项

- **Android 原生代码**：`apps/mobile/android/app/src/main/kotlin/com/soundtitle/soundtitle/`（`MainActivity.kt`、`AudioService.kt`、`SoundTitleWidget.kt`、`SoundTitleTileService.kt`）暂无 JVM 单元测试与 `junit` 依赖。
- **iOS 原生代码**：`AppDelegate.swift` Keychain 逻辑及 Widget Extension / Control Widget target 暂无 XCTest 覆盖。
- **Worker 运行时实测**：`workers/audio-postprocess/node_modules` 缺失，需先安装依赖后才能在本地/Vultr 执行 `npm test`。
- **端到端与真机链路**：真实麦克风采集、AEC3 真机音频流、真实 RX 二进制、真实云存储适配器（`StorageAdapter`）与生产部署链路均尚未接入或实测。
