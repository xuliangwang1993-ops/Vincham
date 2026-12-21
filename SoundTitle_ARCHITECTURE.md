# SoundTitle 声纹语义锁 App
## 总架构合同、视觉母版与 DeepSeek 施工包

> 版本：1.0.0
> 目标栈：Flutter 壳 + Rust Core + `flutter_rust_bridge` + 原生 iOS/Android 音频适配
> 设计基线：深色精密音频仪表盘，所有页面必须复用本文件的 Token 与组件

---

# 第一部分：不可修改的架构合同

## 1.1 技术边界

- Flutter 只负责页面、导航、状态呈现、系统入口编排。
- Rust Core 负责音频帧策略、Echo Gate、钥匙状态机、挑战核验、加密、审计链、上传队列和后期任务协议。
- iOS/Android 原生层只负责系统 API 适配，不能复制业务逻辑。
- 声纹锁侧永远不保存原始录音。被动采样只允许保存加密后的最小声纹特征，且必须受 Echo Gate 和采样策略保护。
- 语义密码使用 scrypt 派生哈希。声纹向量使用 AES-256-GCM。审计日志使用 SHA-256 哈希链。
- HMAC 放行令牌只由 Rust Core 签发。Flutter 不持有签名密钥。
- 所有公开字段和函数签名以下述合同为准。

## 1.2 目录树

```text
soundtitle/
├── apps/
│   └── mobile/
│       ├── pubspec.yaml
│       ├── lib/
│       │   ├── main.dart
│       │   ├── app.dart
│       │   ├── design/
│       │   │   ├── soundtitle_tokens.dart
│       │   │   └── soundtitle_theme.dart
│       │   ├── components/
│       │   │   ├── st_key_badge.dart
│       │   │   ├── st_meter.dart
│       │   │   ├── st_card.dart
│       │   │   └── st_primary_button.dart
│       │   ├── pages/
│       │   │   ├── home_page.dart
│       │   │   ├── enroll_page.dart
│       │   │   ├── gate_page.dart
│       │   │   ├── recordings_page.dart
│       │   │   ├── post_process_page.dart
│       │   │   └── settings_page.dart
│       │   └── bridge/
│       │       └── st_bridge.dart
│       ├── ios/
│       │   ├── Runner/Info.plist
│       │   ├── Runner/AppDelegate.swift
│       │   ├── Audio/AudioSessionAdapter.swift
│       │   ├── Shortcuts/ControlWidget.swift
│       │   └── Widgets/SoundTitleWidget.swift
│       ├── android/app/src/main/
│       │   ├── AndroidManifest.xml
│       │   ├── kotlin/com/soundtitle/app/MainActivity.kt
│       │   ├── kotlin/com/soundtitle/app/AudioService.kt
│       │   ├── kotlin/com/soundtitle/app/SoundTitleTileService.kt
│       │   └── kotlin/com/soundtitle/app/SoundTitleWidget.kt
│       └── test/
├── core/
│   └── soundtitle-core/
│       ├── Cargo.toml
│       └── src/
│           ├── lib.rs
│           ├── error.rs
│           ├── crypto.rs
│           ├── audit.rs
│           ├── gate.rs
│           ├── key_state.rs
│           ├── echo_gate.rs
│           ├── audio.rs
│           ├── upload_queue.rs
│           ├── post_process.rs
│           └── ffi.rs
├── contracts/
│   ├── gate-v1.schema.json
│   ├── upload-v1.schema.json
│   ├── rx-worker-v1.schema.json
│   ├── true-spectral-v1.schema.json
│   └── post-process-provider-v1.schema.json
├── workers/
│   └── audio-postprocess/
│       ├── src/rx_worker.ts
│       ├── src/true_spectral_client.ts
│       └── package.json
├── ci/
│   └── codemagic.yaml
├── docs/
│   ├── threat-model.md
│   └── privacy-data-map.md
└── README.md
```

## 1.3 Rust 合同骨架

以下代码中的文件名、公开签名和字段名均已锁定。

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/error.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[repr(u16)]
pub enum SoundTitleErrorCode {
    InvalidInput = 1001,
    CryptoFailure = 1002,
    KeyNotReady = 1003,
    RedKeyRestricted = 1004,
    VoiceRejected = 1005,
    SemanticPasswordRejected = 1006,
    ChallengeExpired = 1007,
    ChallengeReplay = 1008,
    EchoContamination = 1009,
    AuditChainInvalid = 1010,
    QueueFailure = 1011,
    StorageFailure = 1012,
    ProviderFailure = 1013,
    PermissionDenied = 1014,
    Internal = 1999,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SoundTitleError {
    pub code: SoundTitleErrorCode,
    pub message: String,
    pub retryable: bool,
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/key_state.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyColor { Red, Green }

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum KeyState { Unregistered, RedDayOne, GreenActive, Suspended, Revoked }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeyStatus {
    pub color: KeyColor,
    pub state: KeyState,
    pub enrollment_round: u8,
    pub required_rounds: u8,
    pub can_gate_agent: bool,
    pub can_passive_enroll: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnrollmentRound {
    pub round: u8,
    pub phrase_id: String,
    pub semantic_verified: bool,
    pub voice_verified: bool,
    pub echo_clean: bool,
    pub completed_at_ms: i64,
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/crypto.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EncryptedVoiceprint {
    pub key_id: String,
    pub nonce_b64: String,
    pub ciphertext_b64: String,
    pub aad_b64: String,
    pub algorithm: String, // "AES-256-GCM"
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SemanticPasswordHash {
    pub salt_b64: String,
    pub hash_b64: String,
    pub n: u64,
    pub r: u32,
    pub p: u32,
    pub algorithm: String, // "scrypt"
}

pub trait CryptoVault: Send + Sync {
    fn encrypt_voiceprint(&self, key_id: &str, vector: &[u8], aad: &[u8])
        -> Result<EncryptedVoiceprint, crate::error::SoundTitleError>;
    fn verify_voiceprint(&self, encrypted: &EncryptedVoiceprint, vector: &[u8])
        -> Result<bool, crate::error::SoundTitleError>;
    fn hash_semantic_password(&self, password: &str)
        -> Result<SemanticPasswordHash, crate::error::SoundTitleError>;
    fn verify_semantic_password(&self, password: &str, hash: &SemanticPasswordHash)
        -> Result<bool, crate::error::SoundTitleError>;
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/audit.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuditEvent {
    pub event_id: String,
    pub event_type: String,
    pub actor: String,
    pub outcome: String,
    pub timestamp_ms: i64,
    pub payload_sha256: String,
    pub previous_hash: String,
    pub event_hash: String,
}

pub trait AuditChain: Send + Sync {
    fn append(&mut self, event_type: &str, actor: &str, outcome: &str, payload: &[u8])
        -> Result<AuditEvent, crate::error::SoundTitleError>;
    fn verify(&self) -> Result<bool, crate::error::SoundTitleError>;
    fn export_jsonl(&self) -> Result<String, crate::error::SoundTitleError>;
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/gate.rs

use serde::{Deserialize, Serialize};
use crate::key_state::KeyColor;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum AgentTransport { Mcp, LocalIpc, RestWebhook }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallengeRequest {
    pub protocol_version: String, // "1.0"
    pub agent_id: String,
    pub operation: String,
    pub risk_level: u8,
    pub transport: AgentTransport,
    pub nonce: String,
    pub issued_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateChallenge {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub nonce: String,
    pub expires_at_ms: i64,
    pub required_key: KeyColor,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateVerificationRequest {
    pub protocol_version: String, // "1.0"
    pub challenge_id: String,
    pub semantic_password: String,
    pub voiceprint_vector_b64: String,
    pub audio_session_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateToken {
    pub protocol_version: String, // "1.0"
    pub token: String,
    pub challenge_id: String,
    pub agent_id: String,
    pub operation: String,
    pub issued_at_ms: i64,
    pub expires_at_ms: i64,
    pub nonce: String,
    pub mac_algorithm: String, // "HMAC-SHA256"
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GateDecision {
    pub allowed: bool,
    pub reason_code: String,
    pub token: Option<GateToken>,
    pub audit_event_id: String,
}

pub trait AgentGate: Send + Sync {
    fn issue_challenge(&mut self, request: GateChallengeRequest)
        -> Result<GateChallenge, crate::error::SoundTitleError>;
    fn verify_and_issue(&mut self, request: GateVerificationRequest)
        -> Result<GateDecision, crate::error::SoundTitleError>;
    fn revoke_token(&mut self, token: &str) -> Result<(), crate::error::SoundTitleError>;
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/echo_gate.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FrameDisposition { VoiceprintEligible, SemanticOnly, Discard }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EchoGateFrame {
    pub session_id: String,
    pub pcm16le_b64: String,
    pub timestamp_ms: i64,
    pub aec_residual_db: f32,
    pub echo_probability: f32,
    pub speech_probability: f32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EchoGateResult {
    pub disposition: FrameDisposition,
    pub semantic_interrupt: bool,
    pub echo_probability: f32,
    pub reason: String,
}

pub trait EchoGate: Send + Sync {
    fn classify_frame(&self, frame: EchoGateFrame)
        -> Result<EchoGateResult, crate::error::SoundTitleError>;
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/upload_queue.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum StorageBackend { S3, R2, SupabaseStorage, SharedDirectory }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadMetadata {
    pub recording_id: String,
    pub created_at_ms: i64,
    pub duration_ms: u64,
    pub sample_rate: u32,
    pub channels: u8,
    pub sha256: String,
    pub content_type: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadJob {
    pub job_id: String,
    pub backend: StorageBackend,
    pub object_key: String,
    pub local_path: String,
    pub metadata: UploadMetadata,
    pub offset_bytes: u64,
    pub total_bytes: u64,
    pub attempt: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum UploadStatus { Queued, Uploading, Paused, Completed, Failed }

pub trait UploadQueue: Send + Sync {
    fn enqueue(&mut self, job: UploadJob) -> Result<String, crate::error::SoundTitleError>;
    fn resume(&mut self, job_id: &str) -> Result<UploadStatus, crate::error::SoundTitleError>;
    fn status(&self, job_id: &str) -> Result<UploadStatus, crate::error::SoundTitleError>;
    fn purge_completed(&mut self) -> Result<u64, crate::error::SoundTitleError>;
}
```

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/post_process.rs

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PostProcessRequest {
    pub protocol_version: String, // "1.0"
    pub recording_id: String,
    pub input_object_key: String,
    pub output_object_key: String,
    pub provider: String,
    pub operation: String,
    pub parameters: serde_json::Value,
    pub callback_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum PostProcessState { Submitted, Running, Succeeded, Failed, Cancelled }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PostProcessJob {
    pub job_id: String,
    pub provider: String,
    pub operation: String,
    pub state: PostProcessState,
    pub progress: u8,
    pub output_object_key: Option<String>,
    pub error_code: Option<String>,
    pub updated_at_ms: i64,
}

pub trait PostProcessProvider: Send + Sync {
    fn submit(&self, request: PostProcessRequest)
        -> Result<PostProcessJob, crate::error::SoundTitleError>;
    fn poll(&self, job_id: &str)
        -> Result<PostProcessJob, crate::error::SoundTitleError>;
    fn cancel(&self, job_id: &str)
        -> Result<(), crate::error::SoundTitleError>;
}

pub trait TrueSpectralClient: PostProcessProvider {}
```

## 1.4 跨端桥接函数签名

```rust
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// core/soundtitle-core/src/ffi.rs

pub fn core_initialize(storage_path: String, device_id: String)
    -> Result<(), SoundTitleError>;
pub fn get_key_status() -> Result<KeyStatus, SoundTitleError>;
pub fn start_enrollment(phrase_id: String) -> Result<EnrollmentRound, SoundTitleError>;
pub fn submit_enrollment_round(round: EnrollmentRound, vector_b64: String)
    -> Result<KeyStatus, SoundTitleError>;
pub fn update_semantic_password(password: String) -> Result<(), SoundTitleError>;
pub fn issue_gate_challenge(request: GateChallengeRequest)
    -> Result<GateChallenge, SoundTitleError>;
pub fn verify_gate(request: GateVerificationRequest)
    -> Result<GateDecision, SoundTitleError>;
pub fn classify_echo_frame(frame: EchoGateFrame)
    -> Result<EchoGateResult, SoundTitleError>;
pub fn enqueue_recording(job: UploadJob) -> Result<String, SoundTitleError>;
pub fn get_upload_status(job_id: String) -> Result<UploadStatus, SoundTitleError>;
pub fn submit_post_process(request: PostProcessRequest)
    -> Result<PostProcessJob, SoundTitleError>;
pub fn verify_audit_chain() -> Result<bool, SoundTitleError>;
```

Dart 侧保持同名语义，桥接包装只能转换类型，不能增加业务判断。

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/bridge/st_bridge.dart

abstract final class StBridge {
  static Future<void> coreInitialize(String storagePath, String deviceId);
  static Future<KeyStatus> getKeyStatus();
  static Future<EnrollmentRound> startEnrollment(String phraseId);
  static Future<KeyStatus> submitEnrollmentRound(EnrollmentRound round, String vectorB64);
  static Future<void> updateSemanticPassword(String password);
  static Future<GateChallenge> issueGateChallenge(GateChallengeRequest request);
  static Future<GateDecision> verifyGate(GateVerificationRequest request);
  static Future<EchoGateResult> classifyEchoFrame(EchoGateFrame frame);
  static Future<String> enqueueRecording(UploadJob job);
  static Future<UploadStatus> getUploadStatus(String jobId);
  static Future<PostProcessJob> submitPostProcess(PostProcessRequest request);
  static Future<bool> verifyAuditChain();
}
```

## 1.5 JSON 协议核心约束

所有协议必须携带 `protocol_version`。未知字段允许读取方忽略，已存在字段不得改名或改变类型。

### Gate v1

```json
{
  "$schema":"https://json-schema.org/draft/2020-12/schema",
  "$id":"soundtitle://contracts/gate-v1.schema.json",
  "type":"object",
  "required":["protocol_version","challenge_id","agent_id","operation","nonce","expires_at_ms"],
  "properties":{
    "protocol_version":{"const":"1.0"},
    "challenge_id":{"type":"string","minLength":16},
    "agent_id":{"type":"string","minLength":1},
    "operation":{"type":"string","minLength":1},
    "nonce":{"type":"string","minLength":16},
    "expires_at_ms":{"type":"integer","minimum":0},
    "required_key":{"enum":["Red","Green"]},
    "semantic_password":{"type":"string","minLength":1},
    "voiceprint_vector_b64":{"type":"string","minLength":1},
    "audio_session_id":{"type":"string","minLength":1},
    "token":{"type":["string","null"]},
    "allowed":{"type":"boolean"},
    "reason_code":{"type":"string"},
    "audit_event_id":{"type":"string"}
  },
  "additionalProperties":false
}
```

### 上传、RX CLI 和 True Spectral v1

```json
{
  "$schema":"https://json-schema.org/draft/2020-12/schema",
  "$id":"soundtitle://contracts/post-process-provider-v1.schema.json",
  "type":"object",
  "required":["protocol_version","recording_id","input_object_key","output_object_key","provider","operation","parameters"],
  "properties":{
    "protocol_version":{"const":"1.0"},
    "recording_id":{"type":"string"},
    "input_object_key":{"type":"string"},
    "output_object_key":{"type":"string"},
    "provider":{"enum":["rx-cli","true-spectral"]},
    "operation":{"enum":["denoise","voice_isolation","spectral_rescue","custom"]},
    "parameters":{"type":"object"},
    "callback_url":{"type":["string","null"],"format":"uri"}
  },
  "additionalProperties":false
}
```

RX Worker 只接受白名单命令映射，禁止把用户输入拼成 shell 命令。

```json
{
  "protocol_version":"1.0",
  "provider":"rx-cli",
  "operation":"denoise",
  "parameters":{"preset":"dialogue-clean","strength":0.5},
  "input_object_key":"recordings/abc/input.wav",
  "output_object_key":"recordings/abc/processed/denoise.wav",
  "recording_id":"abc"
}
```

True Spectral 任务必须支持异步回调或轮询，回调签名需包含 `job_id`、`state`、`progress`、`output_object_key`、`sha256`、`error_code`，并使用服务端签名校验。

---

# 第二部分：视觉母版与样板页

## 2.1 视觉方向

- 关键词：克制、精密硬件感、音频仪表盘、暗色工作台、低噪声层级。
- 背景使用 `#0F172A`，卡片使用 `#192134`，主蓝使用 `#1E3A5F`，状态绿使用 `#059669`，危险红使用 `#DC2626`。
- 红钥匙代表首日可用、能力受限、需要完成引导。绿钥匙代表已完成五轮注册，可通过高风险 Gate。
- 红绿颜色必须同时配合文字、图标和状态标签，禁止只靠颜色传达状态。
- 禁止渐变大光斑、玻璃拟态、霓虹描边、Emoji 图标、过度圆润卡片、无意义粒子动画。
- 触控目标最小 44×44 dp。正文基准 16 px，辅助文字不低于 12 px。文本对比度至少 4.5:1。
- 动效表达状态变化，常规 160 ms，强调 240 ms，页面切换 320 ms。必须支持 reduced motion。

## 2.2 Flutter 设计系统 Token

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/design/soundtitle_tokens.dart
import 'package:flutter/material.dart';

abstract final class StColors {
  static const background = Color(0xFF0F172A);
  static const foreground = Color(0xFFFFFFFF);
  static const card = Color(0xFF192134);
  static const muted = Color(0xFF10192E);
  static const mutedForeground = Color(0xFF94A3B8);
  static const primary = Color(0xFF1E3A5F);
  static const accent = Color(0xFF059669);
  static const redKey = Color(0xFFDC2626);
  static const redKeySoft = Color(0xFF451A1A);
  static const greenKey = Color(0xFF10B981);
  static const greenKeySoft = Color(0xFF12352C);
  static const warning = Color(0xFFF59E0B);
  static const divider = Color(0xFF29354D);
  static const focus = Color(0xFFFFFFFF);
}

abstract final class StSpace {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
  static const xxl = 48.0;
}

abstract final class StRadius {
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const pill = 999.0;
}

abstract final class StMotion {
  static const fast = Duration(milliseconds: 160);
  static const standard = Duration(milliseconds: 240);
  static const page = Duration(milliseconds: 320);
}

abstract final class StShadows {
  static const card = <BoxShadow>[
    BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8)),
  ];
  static const key = <BoxShadow>[
    BoxShadow(color: Color(0x66059669), blurRadius: 24, spreadRadius: -8),
  ];
}

abstract final class StType {
  static const display = TextStyle(fontSize: 30, height: 1.15, fontWeight: FontWeight.w700, letterSpacing: -0.4);
  static const title = TextStyle(fontSize: 22, height: 1.25, fontWeight: FontWeight.w700);
  static const body = TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w400);
  static const label = TextStyle(fontSize: 13, height: 1.3, fontWeight: FontWeight.w600, letterSpacing: 0.3);
  static const caption = TextStyle(fontSize: 12, height: 1.35, fontWeight: FontWeight.w400);
  static const mono = TextStyle(fontSize: 13, height: 1.4, fontFamily: 'RobotoMono');
}
```

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/design/soundtitle_theme.dart
import 'package:flutter/material.dart';
import 'soundtitle_tokens.dart';

ThemeData buildSoundTitleTheme() => ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: StColors.background,
  colorScheme: const ColorScheme.dark(
    primary: StColors.primary,
    secondary: StColors.accent,
    surface: StColors.card,
    error: StColors.redKey,
    onPrimary: StColors.foreground,
    onSecondary: Colors.black,
    onSurface: StColors.foreground,
  ),
  textTheme: const TextTheme(
    displayLarge: StType.display,
    headlineSmall: StType.title,
    bodyLarge: StType.body,
    labelLarge: StType.label,
    bodySmall: StType.caption,
  ),
  cardTheme: const CardThemeData(
    color: StColors.card,
    elevation: 0,
    margin: EdgeInsets.zero,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(StRadius.lg))),
  ),
  pageTransitionsTheme: const PageTransitionsTheme(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
    },
  ),
);
```

## 2.3 通用基础组件

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/components/st_key_badge.dart
import 'package:flutter/material.dart';
import '../design/soundtitle_tokens.dart';

class StKeyBadge extends StatelessWidget {
  const StKeyBadge({super.key, required this.color, required this.label});
  final KeyColorView color;
  final String label;
  @override
  Widget build(BuildContext context) {
    final isGreen = color == KeyColorView.green;
    final tone = isGreen ? StColors.greenKey : StColors.redKey;
    final soft = isGreen ? StColors.greenKeySoft : StColors.redKeySoft;
    return Semantics(
      label: '$label钥匙状态',
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: StSpace.md, vertical: StSpace.sm),
        decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(StRadius.pill), border: Border.all(color: tone.withValues(alpha: 0.7))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(isGreen ? Icons.vpn_key_rounded : Icons.key_rounded, color: tone, size: 18),
          const SizedBox(width: StSpace.sm),
          Text(label, style: StType.label.copyWith(color: tone)),
        ]),
      ),
    );
  }
}

enum KeyColorView { red, green }
```

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/components/st_meter.dart
import 'package:flutter/material.dart';
import '../design/soundtitle_tokens.dart';

class StMeter extends StatelessWidget {
  const StMeter({super.key, required this.value, required this.label, this.color = StColors.accent});
  final double value;
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label ${(value * 100).round()}%',
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: StType.caption.copyWith(color: StColors.mutedForeground)),
      const SizedBox(height: StSpace.sm),
      ClipRRect(borderRadius: BorderRadius.circular(StRadius.pill), child: LinearProgressIndicator(value: value.clamp(0, 1), minHeight: 8, color: color, backgroundColor: StColors.muted)),
    ]),
  );
}
```

## 2.4 红绿钥匙锁主页样板

```dart
// LOCKED CONTRACT: DeepSeek 严禁修改任何文件名、公开签名与字段名，只允许实现函数体。
// apps/mobile/lib/pages/home_page.dart
import 'package:flutter/material.dart';
import '../components/st_key_badge.dart';
import '../components/st_meter.dart';
import '../design/soundtitle_tokens.dart';

class SoundTitleHomePage extends StatelessWidget {
  const SoundTitleHomePage({super.key, required this.isGreen, required this.round});
  final bool isGreen;
  final int round;

  @override
  Widget build(BuildContext context) {
    final tone = isGreen ? StColors.greenKey : StColors.redKey;
    final soft = isGreen ? StColors.greenKeySoft : StColors.redKeySoft;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('SoundTitle', style: StType.title),
        actions: [IconButton(tooltip: '设置', onPressed: () {}, icon: const Icon(Icons.tune_rounded))],
      ),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(StSpace.lg), children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('声纹语义锁', style: StType.display),
          StKeyBadge(color: isGreen ? KeyColorView.green : KeyColorView.red, label: isGreen ? '绿钥匙' : '红钥匙'),
        ]),
        const SizedBox(height: StSpace.xl),
        Card(child: Padding(padding: const EdgeInsets.all(StSpace.lg), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 56, height: 56, decoration: BoxDecoration(color: soft, shape: BoxShape.circle), child: Icon(isGreen ? Icons.lock_open_rounded : Icons.lock_outline_rounded, color: tone, size: 28)),
            const SizedBox(width: StSpace.md),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(isGreen ? 'Gate 已就绪' : '首日保护已启用', style: StType.title),
              const SizedBox(height: StSpace.xs),
              Text(isGreen ? '高风险 Agent 操作需要声纹与语义联合核验' : '完成 5 轮功能植入式引导，升级为绿钥匙', style: StType.body.copyWith(color: StColors.mutedForeground)),
            ])),
          ]),
          const SizedBox(height: StSpace.lg),
          StMeter(value: isGreen ? 1 : round / 5, label: isGreen ? '注册完成' : '注册进度 $round / 5', color: tone),
          const SizedBox(height: StSpace.lg),
          SizedBox(width: double.infinity, height: 52, child: FilledButton.icon(
            onPressed: () {}, icon: Icon(isGreen ? Icons.shield_rounded : Icons.arrow_forward_rounded), label: Text(isGreen ? '测试 Gate' : '继续注册'),
            style: FilledButton.styleFrom(backgroundColor: tone, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(StRadius.md))),
          )),
        ]))),
        const SizedBox(height: StSpace.md),
        Row(children: [
          Expanded(child: _MetricCard(icon: Icons.mic_none_rounded, value: '监听关闭', label: '麦克风状态')),
          const SizedBox(width: StSpace.md),
          Expanded(child: _MetricCard(icon: Icons.cloud_done_rounded, value: '已同步', label: '录音队列')),
        ]),
        const SizedBox(height: StSpace.md),
        Card(child: ListTile(contentPadding: const EdgeInsets.all(StSpace.md), leading: const Icon(Icons.verified_user_outlined, color: StColors.accent), title: const Text('审计链完整', style: StType.label), subtitle: const Text('最近验证：刚刚 · SHA-256 链无断点', style: StType.caption)),),
      ])),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.icon, required this.value, required this.label});
  final IconData icon; final String value; final String label;
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(StSpace.md), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, color: StColors.mutedForeground), const SizedBox(height: StSpace.md), Text(value, style: StType.label), const SizedBox(height: StSpace.xs), Text(label, style: StType.caption.copyWith(color: StColors.mutedForeground))]));
}
```

硬规矩：其余页面只能调用 `StColors`、`StSpace`、`StRadius`、`StMotion`、`StShadows`、`StType` 和已定义组件。禁止在页面代码中出现十六进制颜色、裸字号、裸圆角、裸阴影、Emoji 或自创按钮样式。

---

# 第三部分：6 张独立施工工单

每张工单都可单独复制给 DeepSeek。工单之间通过第一部分合同协作，不能互相改合同。

## 工单 1：Rust Core、加密与审计链

```text
你是 SoundTitle 项目的 Rust Core 工程师。只完成 Rust Core、加密和审计链。

允许修改文件白名单：
- core/soundtitle-core/Cargo.toml
- core/soundtitle-core/src/lib.rs
- core/soundtitle-core/src/error.rs
- core/soundtitle-core/src/crypto.rs
- core/soundtitle-core/src/audit.rs
- core/soundtitle-core/src/ffi.rs
- core/soundtitle-core/tests/ 下新增测试

禁止修改：
- contracts/ 下任何文件
- apps/mobile/ 下任何文件
- gate.rs、key_state.rs、echo_gate.rs、upload_queue.rs、post_process.rs
- 任何公开 struct、enum、trait、字段名、函数签名

实现要求：
1. 用成熟 Rust crate 实现 AES-256-GCM、scrypt、SHA-256。密钥来自平台安全存储适配接口，不得硬编码。
2. 声纹只接受向量 bytes，不接受原始录音路径。加密时固定记录 algorithm、nonce、AAD 和 key_id。
3. 语义密码比较必须使用恒定时间比较。禁止日志输出密码、向量、密钥和完整 token。
4. 审计链每条记录包含 payload_sha256、previous_hash、event_hash。启动时恢复链并验证，发现断链返回 AuditChainInvalid。
5. 所有错误返回 SoundTitleError，不能 panic。
6. 为成功、错误、空输入、篡改、重复初始化写单元测试。

机械验收命令，必须全部通过：
- cargo fmt --all -- --check
- cargo clippy --workspace --all-targets --all-features -- -D warnings
- cargo test --workspace --all-features
- rg -n "TODO|FIXME|unwrap\\(|expect\\(" core/soundtitle-core && exit 1 || true
- rg -n "password|voiceprint|secret|token" core/soundtitle-core/src | rg "println!|dbg!|log::(info|debug|warn)!" && exit 1 || true

输出：修改摘要、测试结果、未修改文件确认。不要改合同。
```

## 工单 2：声纹状态机与 Agent Gate

```text
你是 SoundTitle 项目的状态机和 Gate 工程师。只完成 key_state.rs 与 gate.rs 的函数体实现，并补充对应测试。

允许修改文件白名单：
- core/soundtitle-core/src/key_state.rs
- core/soundtitle-core/src/gate.rs
- core/soundtitle-core/tests/key_state_tests.rs
- core/soundtitle-core/tests/gate_tests.rs

禁止修改：
- 第一部分中任何公开类型、字段名、函数签名和文件名
- crypto.rs、audit.rs、echo_gate.rs、upload_queue.rs、post_process.rs
- Flutter 和原生目录
- contracts/ 下任何文件

实现要求：
1. 红钥匙首日可用，只能执行低风险操作。任何 risk_level >= 7 的操作要求 Green。
2. 5 轮注册必须每轮都满足 semantic_verified、voice_verified、echo_clean。不得跳过轮次，不得重复计数。
3. Challenge 使用不可预测 nonce，短时效，必须绑定 agent_id、operation、challenge_id。一次消费，重放失败并写审计。
4. 语义密码与声纹必须联合通过。只念对口令、旁人插话、声纹不匹配、挑战过期都拒绝。
5. Gate token 使用 HMAC-SHA256，短时效，包含操作绑定和 nonce。验证密钥不能暴露给 Flutter。
6. 所有拒绝事件写审计链。错误原因返回稳定 reason_code，不泄露内部秘密。

机械验收命令：
- cargo fmt --all -- --check
- cargo clippy --workspace --all-targets --all-features -- -D warnings
- cargo test --workspace --all-features
- rg -n "TODO|FIXME|unwrap\\(|expect\\(" core/soundtitle-core && exit 1 || true
- rg -n "risk_level|challenge_id|nonce|expires_at_ms" core/soundtitle-core/tests

必须覆盖测试：红钥匙低风险通过、红钥匙高风险拒绝、五轮升级、口令正确声纹错误、声纹正确口令错误、旁人插话、挑战重放、挑战过期、token 操作绑定。
```

## 工单 3：无耳机外放、AEC 和 Echo Gate

```text
你是 SoundTitle 的音频平台工程师。只完成音频采集适配、AEC 管线和 Echo Gate。

允许修改文件白名单：
- core/soundtitle-core/src/audio.rs
- core/soundtitle-core/src/echo_gate.rs
- core/soundtitle-core/tests/echo_gate_tests.rs
- apps/mobile/ios/Audio/AudioSessionAdapter.swift
- apps/mobile/android/app/src/main/kotlin/com/soundtitle/app/AudioService.kt

禁止修改：
- crypto.rs、audit.rs、gate.rs、key_state.rs
- Flutter 页面和设计 Token
- contracts/ 下任何文件
- 任何公开签名和字段名

实现要求：
1. iOS 使用 AVAudioSession playAndRecord、voiceChat、defaultToSpeaker，并处理中断、路由变化、权限失败。
2. Android 使用 VOICE_COMMUNICATION、AcousticEchoCanceler，并处理前台服务、音频焦点和权限失败。
3. Rust 层接入 WebRTC AEC3 或等价成熟 AEC 适配。不要自行伪造 AEC 算法。
4. Echo Gate 对每帧输出 VoiceprintEligible、SemanticOnly 或 Discard。
5. 回声污染帧只能触发 semantic_interrupt，严禁进入被动声纹采样池。
6. 一键录音必须显式开始和结束。缓存录音与声纹采样分离。
7. 不得把原始录音写进声纹锁数据库。

机械验收命令：
- cargo fmt --all -- --check
- cargo clippy --workspace --all-targets --all-features -- -D warnings
- cargo test --workspace --all-features
- flutter analyze
- flutter test
- rg -n "TODO|FIXME|unwrap\\(|expect\\(" core apps/mobile && exit 1 || true
- rg -n "VoiceprintEligible|SemanticOnly|Discard|echo_probability|aec_residual_db" core/soundtitle-core/tests

必须覆盖测试：清洁帧进入声纹候选、回声帧只能 SemanticOnly、严重污染帧 Discard、回声播放中有人说话触发 semantic_interrupt、权限失败、音频中断恢复。
```

## 工单 4：云共享存储、上传队列和后期接口

```text
你是 SoundTitle 的上传与后期管线工程师。只完成上传队列、RX Worker 协议和 True Spectral 客户端协议。

允许修改文件白名单：
- core/soundtitle-core/src/upload_queue.rs
- core/soundtitle-core/src/post_process.rs
- core/soundtitle-core/tests/upload_queue_tests.rs
- workers/audio-postprocess/src/rx_worker.ts
- workers/audio-postprocess/src/true_spectral_client.ts
- workers/audio-postprocess/package.json

禁止修改：
- contracts/ 下任何文件
- Rust 公开类型、字段、签名
- 音频采集、Gate、加密和 UI 文件

实现要求：
1. 支持 S3、R2、Supabase Storage、自建共享目录的抽象后端。
2. 上传必须可断点续传，任务持久化，网络恢复自动重试，并使用指数退避和最大重试次数。
3. 完成后用 SHA-256 校验对象，元数据绑定 recording_id、duration_ms、sample_rate、channels、created_at_ms。
4. 本地缓存清理必须只删除 Completed 且已校验的任务。
5. RX 只允许 denoise 和 voice_isolation。将 operation 映射到固定 argv 数组，禁止 shell 拼接和用户任意参数执行。
6. True Spectral 使用 PostProcessProvider v1，支持 submit、poll、callback、cancel、签名校验、状态幂等。
7. 所有协议必须严格校验 protocol_version 和 schema。

机械验收命令：
- cargo fmt --all -- --check
- cargo clippy --workspace --all-targets --all-features -- -D warnings
- cargo test --workspace --all-features
- npm ci --prefix workers/audio-postprocess
- npm test --prefix workers/audio-postprocess
- flutter analyze
- rg -n "TODO|FIXME|unwrap\\(|expect\\(|child_process.*shell|exec\\(" core workers apps/mobile && exit 1 || true

必须覆盖测试：断点续传、断网重试、哈希不匹配、重复回调幂等、RX 非白名单 operation 拒绝、参数注入字符串不执行、True Spectral 超时和取消。
```

## 工单 5：系统入口、权限和原生桥接

```text
你是 SoundTitle 的 iOS/Android 原生平台工程师。只完成系统入口、权限清单和原生桥接。

允许修改文件白名单：
- apps/mobile/ios/Runner/Info.plist
- apps/mobile/ios/Runner/AppDelegate.swift
- apps/mobile/ios/Audio/AudioSessionAdapter.swift
- apps/mobile/ios/Shortcuts/ControlWidget.swift
- apps/mobile/ios/Widgets/SoundTitleWidget.swift
- apps/mobile/android/app/src/main/AndroidManifest.xml
- apps/mobile/android/app/src/main/kotlin/com/soundtitle/app/MainActivity.kt
- apps/mobile/android/app/src/main/kotlin/com/soundtitle/app/AudioService.kt
- apps/mobile/android/app/src/main/kotlin/com/soundtitle/app/SoundTitleTileService.kt
- apps/mobile/android/app/src/main/kotlin/com/soundtitle/app/SoundTitleWidget.kt

禁止修改：
- Rust Core 和 contracts
- Flutter design、components、pages
- 公开桥接函数签名

实现要求：
1. iOS 配置 NSMicrophoneUsageDescription、后台音频 capability、App Intents/ControlWidget、锁屏和主屏 Widget、快捷菜单、Action Button 可调用入口。
2. Android 配置 RECORD_AUDIO、FOREGROUND_SERVICE、FOREGROUND_SERVICE_MICROPHONE、POST_NOTIFICATIONS 等所需权限，适配版本差异。
3. Android TileService、App Shortcuts、小组件只发送动作到 Flutter/Rust，不复制业务逻辑。
4. 监听、录音、锁状态三个动作都要有用户可见反馈和失败提示。
5. 不允许通过后台入口绕过 Green Key Gate。
6. 权限拒绝时不能循环弹窗，必须给出设置页路径。

机械验收命令：
- flutter analyze
- flutter test
- cd apps/mobile/android && ./gradlew lintDebug testDebugUnitTest
- plutil -lint apps/mobile/ios/Runner/Info.plist
- rg -n "TODO|FIXME|unwrap\\(|expect\\(" apps/mobile/ios apps/mobile/android && exit 1 || true
- rg -n "RECORD_AUDIO|NSMicrophoneUsageDescription|TileService|ControlWidget|AppIntent" apps/mobile/ios apps/mobile/android

输出 iOS/Android 权限清单、入口清单、失败处理说明和测试结果。
```

## 工单 6：全套 UI、联调和 Codemagic CI

```text
你是 SoundTitle 的 Flutter UI 和 CI 工程师。只完成 UI 页面、桥接联调、测试和 Codemagic。

允许修改文件白名单：
- apps/mobile/pubspec.yaml
- apps/mobile/lib/main.dart
- apps/mobile/lib/app.dart
- apps/mobile/lib/design/soundtitle_tokens.dart
- apps/mobile/lib/design/soundtitle_theme.dart
- apps/mobile/lib/components/ 下文件
- apps/mobile/lib/pages/ 下文件
- apps/mobile/lib/bridge/st_bridge.dart
- apps/mobile/test/ 下文件
- ci/codemagic.yaml
- README.md

禁止修改：
- Rust Core 公开合同和 contracts
- iOS/Android 原生实现文件
- 任何 Token 的色值、字号、间距、圆角、阴影、动效时长

实现要求：
1. 完成主页、注册、Gate、录音、后期处理、设置页面。
2. 100% 复用本文件 Token 和基础组件。页面文件不得出现十六进制颜色、裸字号、裸圆角、裸阴影。
3. 红钥匙和绿钥匙必须同时用颜色、文字、图标表达。高风险操作必须明确显示需要绿钥匙。
4. 所有按钮最小 44×44 dp，有 tooltip/semantics，表单有可见 label，错误显示在相关控件附近。
5. 支持 reduced motion、深色模式、屏幕阅读器、动态字体和窄屏无横向溢出。
6. 接入 StBridge，不在 Flutter 侧复制 Gate、加密、审计和上传业务逻辑。
7. Codemagic 支持 Android 构建和无 Mac 的 iOS 构建，签名凭据只引用 Codemagic secure variables，禁止写进仓库。

机械验收命令：
- dart format --output=none --set-exit-if-changed apps/mobile/lib apps/mobile/test
- flutter analyze
- flutter test --coverage
- flutter build apk --debug
- rg -n "TODO|FIXME|unwrap\\(|expect\\(" apps/mobile ci && exit 1 || true
- rg -n "#[0-9A-Fa-f]{6}|fontSize:|BorderRadius\\.circular|BoxShadow" apps/mobile/lib/pages && exit 1 || true
- git diff --check

Codemagic 必须包含：Flutter stable、cargo 构建或预构建 Rust artifact、Android debug/release workflow、iOS workflow、测试步骤、构建产物导出、签名变量引用。不要伪造证书或 provisioning profile。
```

---

# 第四部分：关键节点回炉验收清单

## 里程碑 A：核心安全链闭环

DeepSeek 完成工单 1、2、3、4 后，必须把以下内容交回审查：

- `git diff -- core/soundtitle-core workers contracts`
- `cargo test --workspace --all-features` 完整输出
- Gate 测试报告
- Echo Gate 测试报告
- 上传和后期接口测试报告
- 一段真实设备录音流程截图或录屏，包含权限、外放、回声污染和录音结束状态
- `rg -n "TODO|FIXME|unwrap\\(|expect\\(" core workers` 输出

安全审查逐项检查：

1. 原始录音是否可能进入声纹数据库、审计日志、错误日志或上传元数据。
2. AES-256-GCM nonce 是否唯一，AAD 是否绑定 key_id 和设备上下文。
3. scrypt 参数是否明确、盐是否随机、密码是否恒定时间比较。
4. 审计链是否能检测删除、中间插入、字段改写和顺序改写。
5. Challenge 是否一次消费、短时效、绑定 agent_id 和 operation。
6. 红钥匙是否能绕过高风险 Gate。
7. 只念对口令、声纹错误、旁人插话、回声污染是否全部拒绝或降级到 SemanticOnly。
8. HMAC token 是否短时效、操作绑定、不可由 Flutter 伪造。
9. RX Worker 是否不存在 shell 注入、任意命令、任意路径写入。
10. 上传重试是否幂等，断点续传和校验失败是否可恢复。
11. True Spectral 回调是否验签、幂等、限制状态迁移。
12. 错误消息是否避免泄露密码、声纹、密钥、路径和内部凭据。

## 里程碑 B：移动端产品闭环

DeepSeek 完成工单 5、6 后，必须把以下内容交回审查：

- `git diff -- apps/mobile ci`
- `flutter analyze` 完整输出
- `flutter test --coverage` 完整输出
- `flutter build apk --debug` 完整输出
- Codemagic 构建日志和 iOS 包产物信息
- iPhone 和 Android 真机截图，至少包含主页、红钥匙、绿钥匙、Gate 拒绝、录音、上传、后期处理、设置页
- 375×812、393×852、412×915 三个窄屏截图

视觉走查逐项检查：

1. 所有页面是否复用同一套 Token、卡片、按钮、徽标和仪表条。
2. 红钥匙和绿钥匙是否具备清晰文字、图标、颜色三重区分。
3. 主视觉是否保持深色精密音频仪表盘质感，是否出现渐变、玻璃拟态、Emoji 或自创装饰。
4. 文字对比度是否达标，正文是否至少 16 px，辅助文本是否至少 12 px。
5. 所有触控目标是否至少 44×44 dp，间距是否至少 8 dp。
6. 页面是否支持动态字体、屏幕阅读器、减少动态效果和横竖屏安全区。
7. 错误、加载、上传中、上传失败、权限拒绝、Gate 拒绝是否都有就地反馈。
8. 窄屏是否无横向溢出，长文本是否自然换行。
9. Widget、Tile、快捷入口是否只做动作路由，没有复制安全逻辑。
10. 页面是否没有硬编码颜色、字号、圆角、阴影或未授权的新组件。

## 最终机械门禁

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo test --workspace --all-features
dart format --output=none --set-exit-if-changed apps/mobile/lib apps/mobile/test
flutter analyze
flutter test --coverage
flutter build apk --debug
git diff --check
rg -n "TODO|FIXME|unwrap\\(|expect\\(" core apps/mobile workers ci && exit 1 || true
```

任何一项失败，里程碑不能标记为完成。