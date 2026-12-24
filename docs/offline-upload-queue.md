# 离线上传队列与断点续传（当前实现）

> 状态：Rust Core 的 `SqliteUploadQueue` 已实现并有单测；FFI 入口（`ffi::enqueue_recording` / `ffi::get_upload_status`）目前仍返回 `core_unavailable()`（`Internal`），即 App 还不能真正入队上传。真实 StorageAdapter（S3 / R2 / Supabase Storage / 共享目录）尚未配置。

## 数据结构（`core/soundtitle-core/src/upload_queue.rs`）

- `StorageBackend`: `S3 | R2 | SupabaseStorage | SharedDirectory`
- `UploadJob`: `job_id, backend, object_key, local_path, metadata, offset_bytes, total_bytes, attempt`
- `UploadMetadata`: `recording_id, created_at_ms, duration_ms, sample_rate, channels, sha256, content_type`
- `UploadStatus`: `Queued | Uploading | Paused | Completed | Failed`
- `StorageAdapter` trait：`put_chunk(config, local_path, offset, total_bytes)` 等；由 `StorageAdapterRegistry::register` 按 `StorageBackend` 注入；`adapter_for(backend)` 找适配器，未注册时 `resume_job` 返回 `InvalidInput`。

## 状态机

```text
enqueue_job(job)       → Queued（同一 job_id 幂等，不重复插入）
resume_job(job_id)     → Uploading（需要已注册的 StorageAdapter）
upload_next_chunk      → Uploading（offset 单调递增，分块 ≤ 8 MiB）
record_progress        → 校验 offset 单调、不越界
record_failure         → Failed/重试调度：attempt+1，指数退避
pause                  → Paused
finalize_upload        → 校验本地/远端 SHA-256 与元数据 → Completed
purge_completed_jobs   → 仅删除 Completed 且校验通过的源文件
```

- 重试策略 `RetryPolicy` 默认：`max_attempts = 5`、`base_delay_ms = 1_000`、`max_delay_ms = 300_000`；延迟 = `base * 2^(attempt-1)`，封顶 `max_delay_ms`。
- 持久化：`upload_queue.sqlite3`，目录要求私有（0700），DB 文件 0600，不安全路径（相对路径、symlink）拒绝。
- 分块：`MAX_CHUNK_BYTES = 8 MiB`。
- 校验：`finalize_upload` 比对本地文件与远端对象返回的 info（大小、SHA-256、元数据）；不匹配不进入 Completed。
- 清理：仅 `Completed` 且已验证的 job 才允许 `purge_completed_jobs` 删除 `local_path`。
- 并发：多个 `enqueue_job` 同 job_id 幂等（单行）。

## 已知限制

1. 没有真实 StorageAdapter 实现（S3/R2/Supabase/共享目录的 HTTP 或文件传输代码不存在），只有 trait 与内存测试适配器。
2. FFI 目前不暴露队列：`ffi::enqueue_recording`、`ffi::get_upload_status` 返回 `Internal`（`SoundTitle core is not initialized` 或 `core_unavailable`）；App 的录音页显示「队列未接入」。
3. 上传中的暂停/恢复、失败重试需要 App 侧轮询或后台任务驱动（Flutter 尚未接线）。
4. 本地文件路径由调用方给出；App 必须放在应用沙盒目录内，Core 会拒绝不安全路径。
5. 录音源文件与声纹注册音频分离：声纹注册原始音频绝不进上传队列。

## 参考

- 实现：`core/soundtitle-core/src/upload_queue.rs`
- 测试：`core/soundtitle-core/tests/upload_queue_tests.rs`（11 项）
- Worker 契约：`workers/audio-postprocess/README.md`
