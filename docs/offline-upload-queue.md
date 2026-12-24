# 离线上传队列与断点续传契约

本文档以当前仓库源码为准，说明 `core/soundtitle-core/src/upload_queue.rs` 的持久化队列、状态机、分块续传、重试退避、校验清理规则，以及与 `core/soundtitle-core/src/ffi.rs`、`apps/mobile/lib/pages/recordings_page.dart`、`workers/audio-postprocess/README.md` 对应的当前接线状态与已知限制。

## 1. 数据模型与状态机

### 1.1 `UploadJob` 与 `UploadMetadata`

- `UploadJob` 字段：`job_id`、`backend`（`StorageBackend`：`S3` / `R2` / `SupabaseStorage` / `SharedDirectory`）、`object_key`、`local_path`、`metadata`、`offset_bytes`、`total_bytes`、`attempt`。
- `UploadMetadata` 字段：`recording_id`、`created_at_ms`、`duration_ms`、`sample_rate`、`channels`、`sha256`、`content_type`。
- `UploadJobRecord` 在 `UploadJob` 之外额外持久化 `status`、`verified`、`next_retry_ms`、`last_error_code`，不包含任何凭证材料。
- 入队校验（`validate_job`）：
  - `job_id`、`object_key`、`metadata.recording_id`、`metadata.content_type`、`local_path` 均不得为空白或包含 `\0`。
  - `metadata.sha256` 必须是 64 位 ASCII 十六进制字符。
  - `offset_bytes <= total_bytes <= i64::MAX`。
  - `attempt <= policy.max_attempts`。

### 1.2 `UploadStatus` 枚举与允许转换

`UploadStatus` 包含 5 个状态（SQLite 中对应小写字符串）：

| Rust 枚举 | SQLite `status` | 含义 |
| --- | --- | --- |
| `Queued` | `queued` | 已入队，尚未开始上传 |
| `Uploading` | `uploading` | 正在分块上传或待完成校验 |
| `Paused` | `paused` | 已暂停，等待后续恢复 |
| `Completed` | `completed` | 已完成且通过本地与远端校验（强制 `verified = 1`） |
| `Failed` | `failed` | 上传失败，可能处于重试退避中或已达重试上限 |

`ensure_transition` 仅允许以下状态转换：

```mermaid
stateDiagram-v2
    [*] --> Queued: enqueue_job
    Queued --> Uploading: resume_job
    Uploading --> Paused: pause
    Paused --> Uploading: resume_job
    Uploading --> Failed: record_failure / transfer failure
    Failed --> Uploading: resume_job (未达上限且退避已过)
    Uploading --> Completed: finalize_upload (verified = 1)
    Completed --> [*]: purge_completed_jobs
```

任何其他转换均返回 `InvalidInput("invalid upload state transition")`。数据库表约束同时保证：
- `offset_bytes >= 0`、`total_bytes >= 0`、`offset_bytes <= total_bytes`、`attempt >= 0`。
- `status <> 'completed' OR verified = 1`。

## 2. 幂等 `job_id`

`SqliteUploadQueue::enqueue_job` 在 `BEGIN IMMEDIATE` 事务中按 `job_id` 查询已有记录：
- 若 `job_id` 已存在且 `same_job_identity` 返回 `true`，直接提交并返回 `Ok(existing.job.job_id)`（幂等）。
- 若 `job_id` 已存在但任一身份字段不一致，返回 `QueueFailure("upload job id conflict")`。

`same_job_identity` 比较的字段包括：`backend`、`object_key`、`local_path`、`total_bytes`，以及 `metadata` 中的 `recording_id`、`created_at_ms`、`duration_ms`、`sample_rate`、`channels`、`sha256`（ASCII 忽略大小写）、`content_type`。

## 3. 分块与断点续传

- **单块上限**：`MAX_CHUNK_BYTES = 8 * 1024 * 1024`（8 MiB）。实际读取长度为 `min(remaining, max_chunk_bytes, MAX_CHUNK_BYTES)`；`max_chunk_bytes == 0` 返回 `InvalidInput`。
- **上传前提**：`upload_next_chunk` 仅允许在 `status == Uploading` 且对应 `backend` 已注册 `StorageAdapter` 时执行。若 `offset_bytes >= total_bytes`，直接返回当前 `offset_bytes`。
- **本地读取**：`read_source_chunk` 会校验源文件实际长度等于 `total_bytes`，从 `offset_bytes` 位置精确读取分块；缓冲区使用 `Zeroizing` 在作用域结束时清零。
- **提交偏移**：调用 `adapter.upload_chunk(&job, start_offset, buffer)` 返回已提交偏移量 `committed`。若 `committed < start_offset` 或 `committed > job.total_bytes`，按传输失败记录重试状态。
- **乐观并发更新**：在 `BEGIN IMMEDIATE` 事务中以 `WHERE job_id = ? AND status = 'uploading' AND offset_bytes = start_offset` 更新 `offset_bytes`，若受影响行数不为 1 则返回 `QueueFailure("upload job state changed")`。
- **手动进度更新**：`record_progress` 仅允许在 `Uploading` 状态下将 `offset_bytes` 单调推进到 `[current_offset, total_bytes]` 区间内。
- **暂停与恢复**：`pause` 将 `Uploading` 转为 `Paused`；`resume_job` 检查已注册 adapter 后，将 `Queued`、`Paused` 或满足条件的 `Failed` 转回 `Uploading`，并清空 `next_retry_ms`。

## 4. 重试与指数退避

`RetryPolicy` 默认配置：
- `max_attempts`: `5`
- `base_delay_ms`: `1_000`（1 秒）
- `max_delay_ms`: `300_000`（5 分钟）

校验规则：`max_attempts > 0`、`base_delay_ms > 0`、`max_delay_ms >= base_delay_ms` 且 `max_delay_ms <= i64::MAX`。

退避计算（`delay_for_attempt`）：
- 每次 `record_failure` 将 `attempt` 递增为 `next_attempt`（饱和加 1），写入 `status = 'failed'` 与 `last_error_code = "upload_failed"`。
- 若 `next_attempt >= max_attempts`，`next_retry_ms = None`，后续 `resume_job` 拒绝并返回 `QueueFailure("upload retry limit reached")`。
- 否则按 `min(base_delay_ms * 2^(min(next_attempt - 1, 62)), max_delay_ms)` 计算延迟，设置 `next_retry_ms = now + delay`。
- 退避期未到时调用 `resume_job`，返回可重试错误 `QueueFailure("upload retry backoff not elapsed")`（`retryable: true`）。
- 当 `upload_next_chunk` 中读取源文件、调用 `adapter.upload_chunk` 或返回的 `committed` 越界时，会调用 `record_transfer_failure`，内部走 `record_failure` 并返回 `StorageFailure("storage transfer failed")`，其中 `retryable = state.next_retry_ms.is_some()`。
- 时间源通过 `QueueClock` trait 注入，生产默认使用 `UploadSystemClock`。

## 5. 完成校验（SHA-256 + 元数据）

`finalize_upload` 仅在 `status == Uploading` 且 `offset_bytes == total_bytes` 时执行，依次完成：

1. **本地源文件校验**：`hash_local_file` 按 64 KiB 流式读取并计算 SHA-256；校验 `local_size == job.total_bytes` 且 `sha256_matches(&local_sha256, &job.metadata.sha256)`，否则返回 `StorageFailure("upload digest mismatch")`。
2. **远端对象回读校验**：调用 `adapter.verify_object(&job)` 返回 `RemoteObjectInfo`，校验：
   - `remote.size_bytes == job.total_bytes`
   - `sha256_matches(&remote.sha256, &job.metadata.sha256)`
   - `remote_metadata_matches`：核对 `object_key`、`recording_id`、`created_at_ms`、`duration_ms`、`sample_rate`、`channels`、`content_type` 全部与本地任务一致。
3. **原子标记完成**：在 `BEGIN IMMEDIATE` 事务中二次检查 `status == Uploading`、`verified == 0` 且 `offset_bytes == total_bytes`，更新为 `status = 'completed'`、`verified = 1`、`next_retry_ms = NULL`、`last_error_code = NULL`。

## 6. 清理条件

`purge_completed_jobs` 仅处理同时满足 `status = 'completed' AND verified = 1` 的记录：
1. 删除对应的 `local_path` 文件；若文件已不存在（`ErrorKind::NotFound`）则视为成功，其他 IO 错误返回 `StorageFailure("upload source cleanup failed")`。
2. 在同一 `BEGIN IMMEDIATE` 事务中执行 `DELETE FROM upload_jobs WHERE job_id = ?1 AND status = 'completed' AND verified = 1`。
3. 未完成、暂停或未通过校验（`verified = 0`）的任务不会被清理。

## 7. SQLite 持久化与安全约束

- 队列数据库文件固定为 `<root>/upload_queue.sqlite3`。
- `root` 必须是绝对路径，不得包含 `..`（`Component::ParentDir`），不得是符号链接，目录权限设为 `0700`。
- 数据库文件必须为常规文件，不得是符号链接，权限设为 `0600`。
- 连接配置：`busy_timeout = 5s`、`PRAGMA journal_mode = DELETE`、`PRAGMA synchronous = FULL`、`PRAGMA foreign_keys = ON`。
- 下游音频后处理 worker（`workers/audio-postprocess/README.md`）采用独立的 SQLite 持久化适配器（`SqliteWorkerJobStore`、`SqliteTrueSpectralJobStore`、`SqliteReplayStore`），同样强制 `0700`/`0600`、拒绝符号链接/相对路径并使用 `BEGIN IMMEDIATE`，但使用 `journal_mode=WAL`；worker 状态读取接口均为无副作用只读快照。

## 8. `StorageAdapter` 抽象与当前接线现状

- `StorageAdapter` trait 定义了三个方法：`backend()`、`upload_chunk(job, offset_bytes, data)`、`verify_object(job)`。
- `StorageAdapterConfig` 只包含非敏感字段：`backend`、`bucket`、`endpoint`（可选）、`region`（可选）。队列不接受也不持久化任何访问密钥，凭证仅允许存在于平台层适配器内部。
- `StorageAdapterRegistry::register` 拒绝空 `bucket`、空白 `endpoint`/`region`、与 `adapter.backend()` 不匹配的 `config.backend` 以及同一 backend 的重复注册。
- **当前尚未配置任何真实存储后端**：仓库中只有 trait 与注册表抽象，未接线 S3/R2/SupabaseStorage/SharedDirectory 的实际实现。
- 移动端 `apps/mobile/lib/pages/recordings_page.dart` 当前仅展示静态空队列提示：“当前队列为空” / “上传任务将在 StorageAdapter 接线后显示。”，且“开始主动录音”按钮处于禁用状态（`onTap: null`），提示“暂不可用：可信 Gate 一次性授权未接通。”。

## 9. 已知限制

- **FFI 尚未接通**：`core/soundtitle-core/src/ffi.rs` 中：
  - `enqueue_recording(job: UploadJob)` 当前直接忽略参数并返回 `Err(core_unavailable())`。
  - `get_upload_status(job_id: String)` 当前直接忽略参数并返回 `Err(core_unavailable())`。
- **无真实 `StorageAdapter` 实现**：在平台层注入适配器之前，`resume_job`、`upload_next_chunk`、`finalize_upload` 都会因 `adapter_for` 返回 `None` 而以 `StorageFailure("storage adapter unavailable for backend")` 失败。
- **移动端录音入口未启用**：`RecordingsPage` 无法发起主动录音或查看真实队列状态，依赖可信 Gate 一次性授权与 `StorageAdapter` 接线。
- **队列未暴露暂停/重试/清理 FFI**：`ffi.rs` 目前仅声明了 `enqueue_recording` 与 `get_upload_status` 两个占位函数，未暴露 `pause`、`resume_job`、`upload_next_chunk`、`finalize_upload`、`purge_completed_jobs`。
