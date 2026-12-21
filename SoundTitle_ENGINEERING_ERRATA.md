# SoundTitle Engineering Errata v1.0

本勘误由总架构师签发，优先级高于原施工包中互相冲突的验收文字，但不改变已锁定的公开业务字段和桥接函数语义。

## E1. 合同文件

`SoundTitle_ARCHITECTURE.md` 是设计与公开 API 基线。它本身不得修改。新增实现文件必须遵守其公开名称、字段和函数签名。

## E2. Schema 修正

原文把 challenge、verification、decision 混在一个 Gate schema 中。实现必须拆成：

- `contracts/gate-challenge-v1.schema.json`
- `contracts/gate-verification-v1.schema.json`
- `contracts/gate-decision-v1.schema.json`
- `contracts/upload-v1.schema.json`
- `contracts/rx-worker-v1.schema.json`
- `contracts/true-spectral-v1.schema.json`
- `contracts/post-process-provider-v1.schema.json`

所有 schema 都允许未知字段读取方忽略，因此使用 `additionalProperties: true`。已锁定字段的类型和名称不能改变。

Gate 请求和响应的 `protocol_version` 为 `"1.0"`。挑战请求包含 `agent_id`、`operation`、`risk_level`、`transport`、`nonce`、`issued_at_ms`；挑战响应包含 `challenge_id`、`agent_id`、`operation`、`nonce`、`expires_at_ms`、`required_key`；核验请求包含 `challenge_id`、`semantic_password`、`voiceprint_vector_b64`、`audio_session_id`；决策包含 `allowed`、`reason_code`、`token`、`audit_event_id`。

上传 schema 严格表达 `UploadJob` 和 `UploadMetadata`。RX schema 只允许 `denoise`、`voice_isolation`。True Spectral schema 支持 `spectral_rescue`、`custom`，但必须使用固定 provider 协议，不得进入 RX shell 执行器。

## E3. Workspace

新增仓库根 `Cargo.toml`，仅声明：

```toml
[workspace]
members = ["core/soundtitle-core"]
resolver = "2"
```

Rust crate 仍固定在 `core/soundtitle-core`。

## E4. 私有平台密钥适配

可以新增 `core/soundtitle-core/src/key_provider.rs`，只放私有实现和私有 trait。不得增加、删除或修改第一部分列出的公开 API。平台安全存储通过内部 `SecretProvider` 注入；测试使用内存实现，生产适配由平台桥接注入。

## E5. 工单顺序

先执行 T0（工程骨架和合同 schema），再 T1（Rust crypto/audit），再 T2、T3、T4、T5、T6。T0 允许新增构建配置、测试目录和 schema 文件，但不允许改原合同文件。

## E6. 验收门禁

在 Flutter 工程和原生工程尚未生成前，T1/T2 只运行 Rust 相关门禁。T3/T4 的 Rust/worker 门禁必须运行；Flutter 门禁延后到 T6。不得用“工具缺失”伪造成功，必须把缺失项列为 blocked。

样板页里的 `BorderRadius.circular(StRadius.md)` 是合法 Token 引用。禁止的是页面中出现硬编码数值或十六进制样式，不禁止 Token 引用。

## E7. Git 策略

仓库根固定为 `/srv/soundtitle`。先 `git init -b main`，先提交 T0，再按 `feat/t1-*` 等分支施工。每单完成后必须报告 diff、测试命令和失败项，未经总架构师验收不得自合并或改合同。

## E8. 禁止事项

禁止输出密钥、环境变量值、SSH 私钥、原始音频和用户隐私。禁止为了通过门禁删除测试、放宽安全校验、使用 `unwrap()`/`expect()`、写 TODO 占位逻辑或 shell 拼接用户输入。
