# 可信采集桥最小协议（Trusted Capture Bridge Contract v1）

## 0. 当前状态：fail-closed

当前 `core/soundtitle-core/src/ffi.rs` 中 `start_enrollment`、`submit_enrollment_round`、`update_semantic_password`、`issue_gate_challenge`、`verify_gate` 全部通过 `reject_ffi_operation` 直接拒绝，返回 `SoundTitleErrorCode::PermissionDenied (1014)` 与固定消息 `ffi requires trusted capture and secure storage`（`retryable = false`），并在审计链追加一条 `outcome = "rejected"`、`payload = b"trusted_native_authorization_required"` 的事件。

该 fail-closed 行为由 `ffi.rs` 顶部私有常量 `TRUSTED_CAPTURE_BRIDGE_REQUIRED: bool = true` 标记；本工单不新增任何公开接口、不改变任何运行时行为。

**UI 不得绕过**：Dart/Flutter 层只能通过既有 `StBridge` 调用 Rust FFI，不能传入自建向量、假 token、假 `audio_session_id` 或假 readiness 来解锁；页面在不可用时保持默认禁用并展示 Rust 返回的原因。任何运行期参数（环境变量、Dart 构造参数、调试开关）都不能把受信任入口从 reject 切换为 accept；开关只能由 Rust 侧的编译期受信任构建与平台注入能力共同决定。

## 1. 采集端必须提供什么

可信采集桥是平台原生（iOS/Android/macOS 等）层，负责音频采集、AEC/回声抑制、回声门判决与声纹特征提取；Core 只接受来自该桥的已验证输入，不直接读麦克风、不信任 UI 传来的原始音频或向量。

| 要素 | 最小协议要求 |
|---|---|
| `audio_session_id` | 非空字符串，由原生桥在受信任音频会话启动时生成，并与 `SoundTitleGate::expected_audio_session_id` 完全一致后才可用于注册或核验。一次会话绑定一次挑战/注册轮次；跨会话、缺失或伪造一律拒绝。会话绑定只能在 Rust Core 内部完成，不接受 UI 侧自由指定。 |
| `echo_gate` 判决 | 每帧按 `EchoGateFrame` 提交：`session_id`、`pcm16le_b64`（48 kHz 单声道、10 ms、960 样本 = 1920 字节 PCM16LE 的标准 base64）、`timestamp_ms`、`aec_residual_db`、`echo_probability`、`speech_probability`。由 `PcmEchoGate::classify_frame` 输出 `FrameDisposition`（`VoiceprintEligible` / `SemanticOnly` / `Discard`）与 `semantic_interrupt`。只有 `VoiceprintEligible` 帧可进入声纹向量聚合；`SemanticOnly`（`echo_probability >= 0.1` 或 `aec_residual_db >= -45 dBFS`）只触发语义口令中断路径，不得贡献声纹；`Discard`（静音 < -55 dBFS、`speech_probability < 0.6`、`echo_probability >= 0.85`）不得用于任何凭据。 |
| 帧时间戳单调 | `timestamp_ms` 非负且在同一 `session_id` 内严格递增（10 ms 帧步进）；乱序、重复或负值视为无效帧并中止该会话的采集轮次。切换会话时重置 `EchoGateState`。 |
| 声纹向量来源与格式 | 仅由原生可信采集管线在 `VoiceprintEligible` 帧上聚合生成，以标准 base64 编码的非空原始向量字节传入 `submit_enrollment_round(round, vector_b64)` / `GateVerificationRequest.voiceprint_vector_b64`；注册与核验必须使用同一特征提取版本、维度与字节序，且注册时通过 `CryptoVault::encrypt_voiceprint` 加密保存、核验时通过 `verify_voiceprint` 比对。向量与语义口令不得来自 Dart/网络/日志/持久化明文；Core 在拒绝或使用后立即 `zeroize`，不写审计 payload（审计仅记录 `payload_sha256`），不打印原始向量、口令或 PCM。 |
| 语义口令 | 仅随受信任输入路径进入 `update_semantic_password` / `GateVerificationRequest.semantic_password`，立即 `zeroize`；禁止 UI 缓存或回放。 |

推荐调用顺序（仅在启用开关后）：原生桥启动会话并向 Core 绑定 `audio_session_id` → 逐帧 `classify_frame` 并校验单调时间戳 → 仅对 `VoiceprintEligible` 帧提取向量 → 注册轮次提交 `EnrollmentRound` 与向量（含 `semantic_verified` / `voice_verified` / `echo_clean` 真实判决，不接受客户端自报 `true`）→ `issue_gate_challenge`（协议版本 `"1.0"`，`nonce >= 16` 字符，TTL 30 s）→ 一次性 `verify_gate`（challenge 消费后不可重放，成功发放 TTL 60 s 的 `HMAC-SHA256` token）。

## 2. Core 侧从 reject 改为 accept 的准入条件

必须同时满足以下条件，才允许在 Rust 侧把受信任入口从 `reject_ffi_operation` 切到真实 `SoundTitleGate` / `KeyStateMachine` 实现：

1. **受信任编译期标志**：新增独立的 Cargo feature（如 `trusted-capture-bridge`），仅由已签名、经发布的原生宿主构建启用；默认构建与未签名/调试构建保持 `TRUSTED_CAPTURE_BRIDGE_REQUIRED = true`，即 fail-closed。该标志只能编译期决定，不能由 FFI 参数或 Dart 传入。
2. **平台注入 `SecretProvider`**：按 `SoundTitle_ENGINEERING_ERRATA.md` E4，在私有 `key_provider.rs` 内定义 trait，由原生安全存储（Keychain / Keystore / Secure Enclave）注入密钥材料；Core 的 `CryptoVault`、`VOICEPRINT_KEY_ID`、语义口令哈希和 token HMAC key 均由该 provider 支撑，明文不出安全存储，测试使用内存实现，生产适配由平台桥注射。若 provider 缺失或不可用，仍返回 `PermissionDenied`。
3. **真实 readiness**：`get_gate_readiness()` 当前返回 `transport_ready = false`、`capture_ready = false`（硬编码）。启用前必须由原生桥的真实传输通道与可信采集会话状态驱动这两项；仅当二者为 `true`、密钥状态 `can_gate_agent == true` 且所需 key 颜色满足挑战的 `required_key` 时才进入核验路径。
4. **逐项准入校验**：协议版本 `"1.0"`、`challenge_id` 有效且未消费/未过期、`nonce` 长度 >= 16、`audio_session_id` 与 Core 绑定值一致、`EnrollmentRound` 通过 `validate_enrollment_round`、声纹向量可 base64 解码且非空、审计链完整（`verify_audit_chain()`）。

## 3. 失败错误码与审计事件映射

沿用 `SoundTitleErrorCode`，`reason_code` 写入审计 `payload`（UTF-8 文本，不含原始音频、向量或口令），审计事件仅保存 `payload_sha256` 与链式哈希。

| 失败场景 | 错误码 | reason_code | event_type / actor / outcome |
|---|---|---|---|
| 受信任桥未接通，UI 直接调用受信任 FFI（当前所有调用） | `PermissionDenied (1014)`，`ffi requires trusted capture and secure storage` | `trusted_native_authorization_required` | `enrollment.start` / `enrollment.round` / `enrollment.password` / `gate.challenge` / `gate.verify`，actor `ffi`，`rejected` |
| 会话缺失、跨会话或 `audio_session_id` 不匹配 | `InvalidInput (1001)` | `audio_session_mismatch` | `gate.verify`，挑战 `agent_id`，`rejected` |
| 帧格式/长度/指标非法、时间戳非单调、session 不一致 | `InvalidInput (1001)` | `invalid_request`（注册侧 `invalid_enrollment`） | `gate.verify` / `enrollment.round`，`rejected` |
| 回声污染（`echo_probability >= 0.85` 或残差过高） | `EchoContamination (1009)` | `echo_contamination` | `gate.verify` / `enrollment.round`，`rejected` |
| 挑战未找到 / 已消费重放 / 已过期 | `InvalidInput (1001)` / `ChallengeReplay (1008)` / `ChallengeExpired (1007)` | `challenge_not_found` / `challenge_replay` / `challenge_expired` | `gate.verify`，`rejected` |
| 密钥未就绪、未激活、红键受限、暂停或吊销 | `KeyNotReady (1003)` / `PermissionDenied (1014)` / `RedKeyRestricted (1004)` | `key_not_ready` / `key_not_active` / `red_key_restricted` / `key_suspended` / `key_revoked` | `gate.verify` / `key.state`，`rejected` |
| 凭据未注入（语义哈希、加密声纹或会话绑定缺失） | `KeyNotReady (1003)` | `credentials_not_ready` | `gate.verify` / `enrollment.round`，`rejected` |
| 语义口令不匹配 | `SemanticPasswordRejected (1006)` | `semantic_password_rejected` | `gate.verify`，`rejected` |
| 声纹向量非法或比对失败 | `VoiceRejected (1005)` | `voiceprint_rejected` | `gate.verify` / `enrollment.round`，`rejected` |
| 安全存储/加密失败（含 `SecretProvider` 不可用） | `CryptoFailure (1002)` / `StorageFailure (1012)` / `ProviderFailure (1013)` | `crypto_failure` | `gate.verify` / `enrollment.round`，`rejected` |
| 审计链损坏或写入失败 | `AuditChainInvalid (1010)` / `StorageFailure (1012)` | 不追加新事件（链校验失败） | 通过 `verify_audit_chain()` / `get_audit_tail()` 暴露 |
| 上传队列或内部异常 | `QueueFailure (1011)` / `Internal (1999)` | `queue_failure` / `internal` | 按操作对应 `event_type`，`rejected` |
| 成功一次性核验（仅启用后） | 无错误 | `allowed` | `gate.verify` `allowed`、`gate.token` `issued` / `consumed` / `revoked` |

## 4. 不可绕过清单

- 禁止 UI/Dart 自行判定 `capture_ready` / `transport_ready` 或构造 `GateDecision` / `GateToken`。
- 禁止在客户端保存、生成或回放声纹向量、语义口令与 token。
- 禁止用 `TODO`、占位常量或假成功响应替代受信任桥；失败时只展示 Rust `SoundTitleError.message`。
- 禁止放宽容错（例如放宽回声阈值、跳过单调时间戳校验、跳过审计链校验）以让受信任入口提前可用。
