# Worker 回调签名与安全边界说明

本文档以 `workers/audio-postprocess/` 当前源码（`README.md` 与 `src/*.ts`）为准，记录 RX CLI Worker、True Spectral 客户端、回调信封校验与 SQLite 持久化存储的安全边界、配置约束及尚未完成项。

## 1. RX CLI Worker（`src/rx_worker.ts`）

### 1.1 允许的操作与命令模板约束

- **操作白名单**：`RX_OPERATIONS` 仅允许 `denoise` 和 `voice_isolation`（同时在请求校验与 schema enum 中强制约束）。
- **无 shell 启动**：`NodeSpawnRxProcessRunner` 使用 `spawn(spec.executable, [...spec.args], { shell: false, stdio: ['ignore', 'pipe', 'pipe'], env: { PATH: '/usr/bin:/bin', LANG: 'C', LC_ALL: 'C' }, windowsHide: true })`，不经过 shell，仅传入极简环境变量。
- **固定 argv 模板**：
  - `executable` 必须是绝对路径，不得为空或包含 `\0`、`\n`、`\r`、`{`、`}` 或占位符。
  - `argv` 每项不得为空、超过 `4_096` 字符或包含控制字符（`\0`、`\n`、`\r`）。
  - 仅允许白名单占位符：`{input}` 与 `{output}` 必须各出现 **恰好 1 次**；`{preset}` 与 `{strength}` 各最多出现 **1 次**；其他包含 `{` 或 `}` 的参数一律拒绝并抛出 `config_invalid`。
- **参数校验**：`strength` 必须为 `[0, 1]` 之间的有限数值；`preset` 必须为字符串。
- **确定性任务 ID**：基于 `provider`、`operation`、`recording_id`、`input_object_key`、`output_object_key` 计算 SHA-256，取前 32 位十六进制字符并加前缀 `rx-`。

### 1.2 路径与符号链接拒绝

`resolveSafePath` 对 `input` 与 `output` 均执行严格检查，违规统一抛出 `unsafe_path`：

- `storageRoot` 必须是绝对路径、不得包含 `\0`/`\n`/`\r`，`lstat` 必须为真实目录，且 `path.resolve(realpath(storageRoot)) === path.resolve(storageRoot)`（防止根目录自身或父级是符号链接）。
- `objectKey` 必须通过 `isSafeObjectKey` 校验；逐段拼接后必须始终位于 `${realRoot}${path.sep}` 前缀之下。
- 对路径的每一级段执行 `lstat`：
  - 任意一级为 `symlink` 直接拒绝（`unsafe_path`）。
  - 中间段必须为 `directory`。
  - 末段：输入必须存在且为 `file`（否则 `input_missing`）；输出若存在则必须为 `file`（否则 `output_invalid`）。

### 1.3 超时、输出大小与并发限制

`validateConfig` 对各项资源上限的硬性边界：

| 配置项 | 允许范围 | 默认值 |
| --- | --- | --- |
| `timeoutMs` | `1` – `3_600_000`（ms） | 必填 |
| `maxOutputBytes` | `1` – `2_147_483_647`（bytes） | 必填 |
| `maxStdoutBytes` | `1` – `16_777_216`（bytes） | 必填 |
| `maxStderrBytes` | `1` – `16_777_216`（bytes） | 必填 |
| `maxConcurrentJobs` | `1` – `64` | `2` |

- **超时与取消**：`invokeRunner` 与 `NodeSpawnRxProcessRunner` 均设超时定时器与 `AbortSignal` 监听；触发超时、取消或 stdout/stderr 超限时调用 `child.kill('SIGKILL')`。
- **并发控制**：通过 `acquireSlot` / `releaseSlot` 信号量队列限制同时运行的进程数，等待期间可被 `AbortSignal` 取消。

## 2. True Spectral 客户端（`src/true_spectral_client.ts`）

### 2.1 运行时密钥注入与配置校验

- **Secret 名称隔离**：`apiKeySecretName` 与 `callbackSecretName` 均必须通过 `isValidSecretName` 校验，且二者 **不能相同**。
- **按请求加载**：所有请求都通过注入的 `RuntimeSecretProvider.getSecret(name)` 动态获取密钥；密钥缺失或抛错时在发起网络 I/O 前直接拒绝。
- **URL 与超时约束**：`baseUrl` 仅允许 `http:` 或 `https:`，禁止包含 `username`、`password`、query（`search`）或 fragment（`hash`）；`timeoutMs` 限制在 `1` – `600_000` ms。
- **回调配置约束**：`callbackToleranceMs` 限制在 `1` – `3_600_000` ms；`callbackMaxBodyBytes` 限制在 `1` – `16_777_216` bytes。

### 2.2 生产构造与强制持久化存储

- `TrueSpectralClient` 构造函数和生产工厂 `createProductionTrueSpectralClient()` 都强制校验：
  - `dependencies.jobStore.durability === 'durable'`（并具备 `create`、`get`、`update`）。
  - `dependencies.replayStore.durability === 'durable'`（并具备 `claim`）。
- 缺失任一存储或 `durability` 不是 `'durable'` 时，直接抛出 `TrueSpectralError('config_invalid')`。
- `RxWorker` 同样强制要求 `dependencies.jobStore.durability === 'durable'`。
- 生产代码不存在内存（in-memory）回退实现。

## 3. 回调信封签名与重放防护（`src/callback_envelope.ts`）

`CallbackEnvelopeVerifier.verify(rawEnvelope, rawBody)` 按以下顺序执行 fail-closed 校验：

1. **信封结构**：`rawEnvelope` 必须是仅含 `webhook_id`、`timestamp`、`body_sha256`、`signature` 四个字段的纯对象；`webhook_id` 匹配 `/^[A-Za-z0-9_-]{8,128}$/`，`timestamp` 为非负安全整数，`body_sha256` 与 `signature` 为 64 位小写十六进制。
2. **Body 长度与时间窗**：`rawBody` 非空且不超过 `maxBodyBytes`；`|nowMs - envelope.timestamp| <= toleranceMs`，否则抛 `callback_timestamp_invalid`。
3. **运行时取密钥**：调用 `secrets.getSecret(secretName)`，失败或空值抛可重试的 `callback_secret_unavailable`。
4. **HMAC-SHA256 验签**：签名原文为：
   ```text
   v1
   <webhook_id>
   <timestamp>
   <body_sha256>
   ```
   使用 `createHmac('sha256', secret)` 计算十六进制摘要，并通过 `timingSafeEqual`（恒定时间比较）与 `envelope.signature` 比对，不匹配抛 `callback_signature_invalid`。
5. **Body 摘要与 JSON Schema 校验**：计算 `rawBody` 的 SHA-256 并恒定时间比对 `envelope.body_sha256`；用严格 UTF-8 `TextDecoder` 解码并 `JSON.parse`，通过 `validateCallbackBody` 校验精确 6 个字段（`job_id`、`state`、`progress`、`output_object_key`、`sha256`、`error_code`）及其状态组合约束：
   - `Succeeded`：`output_object_key` 与 `sha256` 必填，`error_code` 必须为 `null`。
   - `Failed`：`error_code` 必填，`sha256` 必须为 `null`。
   - `Cancelled`：`output_object_key` 与 `sha256` 必须为 `null`。
   - `Submitted` / `Running`：`output_object_key`、`sha256`、`error_code` 必须均为 `null`。
6. **持久化重放声明**：调用 `replayStore.claim(envelope.webhook_id, envelope.timestamp + toleranceMs, nowMs)`；若返回 `false` 抛 `callback_replayed`。

## 4. SQLite 持久化适配器（`src/sqlite_stores.ts`）

提供三个声明 `durability = 'durable'` 的实现：

- `SqliteReplayStore`（表 `webhook_replay_claims`）
- `SqliteWorkerJobStore`（表 `rx_jobs`）
- `SqliteTrueSpectralJobStore`（表 `true_spectral_jobs`）

共同安全与持久化约束：

- 数据库路径必须为绝对路径，长度不超过 `4_096`，不含 `\0`/`\r`/`\n`。
- 父目录不存在时以 `0o700` 创建；拒绝目录或数据库文件为符号链接；打开文件时使用 `O_RDWR | O_CREAT | O_NOFOLLOW` 和 `0o600` 权限，随后执行 `chmodSync(dbPath, 0o600)`。
- SQLite 配置：`PRAGMA journal_mode = WAL`、`PRAGMA synchronous = FULL`、`PRAGMA busy_timeout = 5000`、`PRAGMA temp_store = MEMORY`，开启外键约束。
- 写操作在 `BEGIN IMMEDIATE` 事务中执行；只持久化标识、状态、object key、受限元数据及错误码，不写入原始音频、API key、签名或密钥。

## 5. 开发/测试与生产的区别

| 维度 | 开发 / 测试 | 生产 |
| --- | --- | --- |
| 持久化存储 | `test/fakes.ts` 提供显式命名的测试专用 deterministic fakes | 必须注入 SQLite 等真实 `durability: 'durable'` 适配器（如 `SqliteWorkerJobStore`、`SqliteTrueSpectralJobStore`、`SqliteReplayStore`） |
| 密钥来源 | 测试注入假 `RuntimeSecretProvider` | 通过平台运行时密钥提供方动态加载，按请求取用 |
| 进程 / HTTP 传输 | 可注入模拟 `RxProcessRunner` / `HttpTransport` | `NodeSpawnRxProcessRunner` / `FetchHttpTransport` |

## 6. 尚未完成项

- **真实 RX 二进制未接入**：仓库仅包含 `RxWorker` 契约与 `NodeSpawnRxProcessRunner`，未集成或验证真实的 RX 可执行文件。
- **真实云存储后端未接入**：Worker 仅处理本地 `storageRoot` 下的安全路径与对象 key 校验，未对接真实 S3/R2/SupabaseStorage。
- **生产部署与运行时密钥基础设施未落地**：未提供生产环境的进程编排、真实 `RuntimeSecretProvider` 实现及数据库目录运维配置。
- **移动端/FFI 未接通**：`core/soundtitle-core/src/ffi.rs` 中 `submit_post_process` 尚未接线（仍返回不可用占位错误）。
