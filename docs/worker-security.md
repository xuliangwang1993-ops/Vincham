# Worker 安全边界：RX CLI 与 True Spectral

本文只描述 `workers/audio-postprocess` 现有代码的实现，不把未接线能力写成已完成。

## RX CLI Worker（`src/rx_worker.ts`）

- 允许的操作只有 `denoise` 和 `voice_isolation`（`RxOperation` 枚举；其他值在 schema 校验时抛 `unsupported_operation`）。
- 子进程通过 Node `child_process.spawn(executable, args, { shell: false })` 启动，不经 shell 拼接；`RxCommandTemplate` 的 argv 由代码固定位置替换，不允许把用户输入拼进命令行。
- 输入/输出路径在 `storageRoot` 下校验：`lstat` + `realpath`，拒绝 symlink、越界路径、非 file；输入是 symlink 直接拒绝。
- 超时：`timeoutMs` 必须为正且 ≤ 3,600,000（1 小时）；超时后子进程 `SIGKILL`，任务失败可重试。
- 输出大小：`maxOutputBytes` 必须为正且 ≤ 2,147,483,647；超出即失败，不把超大数据写盘。
- 并发：`maxConcurrentJobs` 默认 2，范围 1..64；超过时报 `concurrency_limit`。
- 状态持久化：`WorkerJobStore.durability` 必须是 `'durable'`；生产构造要求持久 `WorkerJobStore`（SQLite 实现见 `src/sqlite_stores.ts`）和持久 `ReplayStore`，否则拒绝构造。
- 写入只用 `BEGIN IMMEDIATE` 事务；只存标识、状态、对象键、元数据与错误码，不存原始音频、API key、签名或密钥。
- 只读接口：`getJob(jobId)` 返回持久记录的拷贝，不改状态、不调用 runner；损坏记录 fail-closed（`internal_error`）。

## True Spectral 客户端（`src/true_spectral_client.ts` + `src/callback_envelope.ts`）

- 任务协议：`submit` / `poll` 走 HTTP transport，`apiKeySecretName` 是必需配置；每次请求通过注入的 `RuntimeSecretProvider.getSecret(name)` 取 Bearer token，不读环境变量明文、不入日志。
- 回调验证：`CallbackEnvelope` 含 `webhook_id / timestamp / body_sha256 / signature`；用 HMAC + 常量时间比较验证签名、校验 body SHA-256 与时间戳容差（`CallbackVerifierConfig.toleranceMs`），失败分别报 `callback_signature_invalid`、`callback_timestamp_invalid`、`callback_body_invalid`。
- 重放：`ReplayStore.claim(webhookId, expiresAtMs, nowMs)` 必须持久化（`durability: 'durable'`，SQLite 实现）——重启后同一 webhook 不能再被接受；重复回调报 `callback_replayed`。
- Job 状态机：`Submitted → Running → Succeeded | Failed | Cancelled`，状态转换由持久 `WorkerJobStore` CAS 驱动；只有 `Succeeded` 且校验通过才记录 `output_object_key`、`sha256`，`getVerifiedOutput(jobId)` 只读返回已校验输出元数据。
- 只读：`poll(jobId)` 对终态任务直接返回持久记录、不发起 HTTP 请求；`getVerifiedOutput` 不会修改 job 或 claim 状态。

## 开发测试 vs 生产

- 测试代码提供内存版 `TestOnlyWorkerJobStore` / 内存 ReplayStore，仅用于单测；生产构造函数拒绝非 durable 存储。
- `npm test` 当前 34 项测试全部通过；`npm run typecheck` 通过。

## 尚未完成（不得假装已完成）

- 没有真实 RX CLI 二进制、没有真实云存储上传代码（S3/R2/Supabase/共享目录 adapter 仅在 Rust 队列侧有 trait，无网络实现）。
- 没有生产部署、密钥注入服务（secret provider）和真实 HTTP transport 实现；Worker 未接入 App 或云端。
- Flutter 侧 Post Process 页显示“未接线”，不会发送任务。
