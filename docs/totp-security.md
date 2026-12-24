# TOTP 模板与绑定安全审查说明

> 本文以当前代码为准，覆盖：
> `core/soundtitle-core/src/totp.rs`、`totp_vault.rs`、`ffi.rs` 的 `totp_*` / `get_totp_policy_status`，
> 以及 `apps/mobile/lib/pages/totp_page.dart`、`totp_policy_page.dart`。
> 文中“密钥”分别指 TOTP 账号密钥（Base32 secret）和加密仓库用的 32 字节 vault key，二者不要混淆。

## 1. 支持的 `otpauth://` URI 子集

解析入口为 `TotpAccount::from_otpauth_uri`，只接受 `otpauth://totp/...`（协议头 `otpauth://totp/` 大小写不敏感）。

### 1.1 接受的输入

- **长度**：整个 URI 不超过 `2048` 字节。
- **路径**：`otpauth://totp/<path>?<query>`，必须包含 `?`，并经过 percent-decoding。
  - 若 `<path>` 含 `:`：冒号前为 `issuer`，冒号后为 `label`，两者去首尾空白。
  - 若不含 `:`：`issuer` 为空字符串，`label` 为整个路径去首尾空白。
- **查询参数**（参数名大小写不敏感，用 `&` 分隔；未知参数忽略）：
  - `secret`：必需，percent-decoding 后做 Base32 解码；重复出现多个 `secret` 会拒绝。
  - `issuer`：可选，会覆盖路径中的 `issuer`；该参数把 `+` 当作空格，再做 percent-decoding。
  - `algorithm`：可选，大小写不敏感地接受 `SHA1`、`SHA256`、`SHA512`。
  - `digits`：可选，整数，只接受 `6`、`7`、`8`。
  - `period`：可选，整数秒，只接受 `1` 到 `300`（含端点）。
- **Base32 secret**：
  - 接受标准 Base32 字母 `A-Z`/`a-z` 和数字 `2-7`；末尾的 `=` 填充被忽略。
  - 解码时忽略空格和 `-`（便于粘贴带分隔符的 key）。
  - 解码后的字节长度必须在 `10` 到 `128` 字节之间（含端点）。
- **默认值**：未指定时 `algorithm = SHA1`、`digits = 6`、`period = 30_000 ms`（30 秒）。
- **已存储账号重建**：`TotpAccount::from_parts` 同样限制 secret `10..=128` 字节、digits `6..=8`、period `1_000..=300_000 ms` 且必须是 1000 的倍数；存储的算法名只能是 `SHA1`/`SHA256`/`SHA512`。

### 1.2 拒绝的输入（返回 `InvalidInput`）

- URI 为空、不是 `otpauth://totp/` 前缀（如 `https://...`、`otpauth://hotp/...`），或超过 `2048` 字节。
- 没有 `?` 查询串，或缺少 `secret` / `secret` 解码后为空。
- 路径或查询参数 percent-encoding 非法（如 `%zz`、`%4`），或 percent-decoding 后不是合法 UTF-8。
- `secret` 含 Base32 之外的字符；Base32 解码后长度小于 10 或大于 128 字节。
- 重复的 `secret` 参数。
- 不支持的算法（如 `MD5`）；`digits` 无法解析或不在 `6..=8`；`period` 无法解析或不在 `1..=300`（如 `0`、`-30`）。
- 注意：`totp.rs` 测试也覆盖空 URI、`https://example.com`、`otpauth://hotp/...`、`otpauth://totp/me`（无 `?`）、`otpauth://totp/示`、`otpauth://totp/me?secret=` 等拒绝用例，并断言错误 message 不泄露 secret 片段。

接受的变体包括：大小写混合的前缀、percent-encoded 的 label/issuer（如 `%E7%A4%BA%E4%BE%8B:me%2Bwork%40example.com`）、带空格/连字符/`=` 填充的 Base32 secret、查询中的 `image=x` 等未知参数被忽略、`issuer` 查询参数覆盖路径 issuer，以及无 issuer 只有 label 的 URI。

## 2. 算法、默认值与 RFC 6238 测试向量

### 2.1 计算实现

- 使用 `HMAC-SHA1` / `HMAC-SHA256` / `HMAC-SHA512` 对时间步长计数器（大端 8 字节）计算 MAC，再按 RFC 4226 动态截断（`offset = last_byte & 0x0f`，取 4 字节并屏蔽最高位），最后对 `10^digits` 取模，左侧补零到 `digits` 位。
- 时间步长为 `now_ms / period_ms`；`now_ms < 0` 返回 `InvalidInput`。
- 默认 `6` 位、`30` 秒、`SHA1` 由解析器初始值决定，测试 `defaults_to_six_digits_and_thirty_seconds` 验证了默认值及前导零保留（`59_999 ms` 与 `30_000 ms` 均为 `287082`，`60_000 ms` 改变；`1_111_111_109_000 ms` 为 `081804`）。

### 2.2 RFC 6238 测试向量

`core/soundtitle-core/tests/totp_tests.rs::matches_every_rfc_6238_vector` 使用 RFC 6238 的种子 `"1234567890..."`（SHA1 20 字节、SHA256 32 字节、SHA512 64 字节）和 `digits=8`，验证以下全部时间点与结果码：

| 算法 | 种子字节数 | T=59 | T=1111111109 | T=1111111111 | T=1234567890 | T=2000000000 | T=20000000000 |
| --- | ---: | --- | --- | --- | --- | --- | --- |
| SHA1 | 20 | `94287082` | `07081804` | `14050471` | `89005924` | `69279037` | `65353130` |
| SHA256 | 32 | `46119246` | `68084774` | `67062674` | `91819424` | `90698825` | `77737706` |
| SHA512 | 64 | `90693936` | `25091201` | `99943326` | `93441116` | `38618901` | `47863826` |

测试文件中的 Base32 种子常量分别是 `SEED_20`、`SEED_32`、`SEED_64`；该测试确认 `SHA1`/`SHA256`/`SHA512` 三条路径和 8 位补零结果都与 RFC 6238 向量一致。

## 3. TOTP 密钥加密、vault key 与存储边界

### 3.1 vault key 来源与 32 字节约束

- `ffi::totp_open_vault(device_key_b64)` 对传入值做标准 Base64 解码并去除首尾空白；解码后必须恰好 **32 字节**，否则返回 `InvalidInput("invalid totp vault key")`。输入字符串与临时字节缓冲区会被清零，32 字节 key 复制进 Rust 后以 `Zeroizing<[u8; 32]>` 存入已打开的 `TotpVault`，调用结束前清零栈上临时 key。
- Flutter 侧 `SecureKeyChannel.vaultKey()` 通过 MethodChannel `getOrCreateVaultKey` 读取 Base64 的 32 字节 vault key；平台返回 null/空串或插件异常时返回 null，`app.dart` 此时保持 vault 关闭。
- **Android**（`MainActivity.kt`）：首次使用时由 `SecureRandom` 生成 32 字节 vault key；用 Android Keystore 中的 AES-256-GCM 密钥（alias `soundtitle.totp.vault.key.v1`，不要求用户认证）包裹，只在应用私有 `SharedPreferences`（`soundtitle_secure_store` / key `totp_vault_key_v1`）保存 Base64(IV):Base64(ciphertext)，明文 vault key 不落盘。Keystore 密钥或密文缺失其一则 fail-closed，不会静默生成新 key。
- **iOS**（`AppDelegate.swift`）：首次使用时生成 32 字节随机 vault key，以 generic password 保存到 Keychain（service `com.soundtitle.soundtitle.vault`、account `totp-vault-key-v1`、`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不随备份/迁移离开设备），返回其 Base64。
- 更完整的换机/备份边界见 `docs/key-backup.md`；当前没有明文导出或恢复接口。

### 3.2 账号密钥的 AES-256-GCM 封装

- 每个账号的 TOTP secret 在 `totp_vault.rs` 中由 `Aes256Gcm` 加密，使用 `OsRng` 生成每次独立的 12 字节 nonce；SQLite 只保存 `secret_nonce` 和 `secret_ciphertext`（密文包含认证 tag）。
- secret 的 AAD 是长度前缀编码的：
  `DOMAIN_SECRET = "soundtitle.totp.secret.v1"`、`install_hash`（`SHA-256("soundtitle.totp.install.v1" \0 || device_id)`）、`account_id`、`issuer`、`label`、`algorithm`、`digits`、`period_ms`。
  因此密文绑定安装实例、账号 id 和全部展示/计算元数据；换 key、换安装实例、交换行或篡改元数据都会解密失败。
- vault 元数据另用 `AES-256-GCM` 保存一个校验密文，明文为固定值 `soundtitle.totp.vault.check.v1`，AAD 绑定 `DOMAIN_CHECK = "soundtitle.totp.check.v1"`、`install_hash`、`key_id`（`platform-vault-key-v1`）。打开时检查版本、`key_id`、`install_hash`，再解密校验值；不匹配分别返回 `PermissionDenied`/`KeyNotReady`/`CryptoFailure` 等错误，且打开时会逐一尝试解密所有已存 secret，任一损坏即视为 vault damaged。
- 存储路径要求绝对路径、无 `..`、非符号链接目录/文件；目录权限设为 `0700`，SQLite 文件权限设为 `0600`，启用 `journal_mode=DELETE`、`synchronous=FULL`、`foreign_keys=ON`。既有 vault 还校验行数/唯一性（`UNIQUE(issuer, label)`），`account_id` 为随机 16 字节的 32 位十六进制字符串。

### 3.3 明文不入盘、不入日志的边界

- SQLite 中持久化的是：账号元数据（`account_id`、`issuer`、`label`、`algorithm`、`digits`、`period_ms`、`created_at_ms`、`last_used_step`）以及 `secret_nonce`、`secret_ciphertext`；不保存原始 `otpauth://` URI 或 Base32 secret 明文。测试 `stores_secrets_encrypted_and_survives_reopen` 直接读取数据库字节，断言不含 Base32 种子字符串，也不含解码后的 `12345678901234567890`。
- `TotpImportAccount` 在 FFI 边界接收 `uri: String`，进入 `with_core_state` 后立即 `zeroize()`；解析中的 Base32 解码结果和生成的验证码使用 `Zeroizing`；`TotpAccount`/`TotpVault` 的 `Debug` 输出固定为 `[redacted]`，不打印 secret 或内部状态。
- 当前 `totp.rs`、`totp_vault.rs`、`ffi.rs` 的 TOTP 路径没有日志/`println!` 输出，`totp_*` FFI 接口也没有追加审计事件；验证码明文只作为 `TotpCode.code` 返回给 Flutter 在屏幕上显示（以及用户核对时在内存中比较），不属于磁盘或日志持久化。
- 说明：加密保护的是账号 secret 和 vault 校验值；`issuer`、`label`、`account_id`、算法/位数/周期等元数据是明文列，可能暴露账号数量和站点名。数据库整文件删除或回滚到旧副本不由加密本身检测（需要外部锚点）。

### 3.4 重导入的密钥轮换与重置语义

- 对已存在的 `(issuer, label)` 再次导入时，保留原 `account_id` 和创建记录，使用新的 `secret` 与新的随机 nonce 重新加密，并更新 `algorithm`、`digits`、`period_ms`；同时把 `last_used_step` 置为 `NULL`、丢弃内存中的 `TotpReader`。
- 因此重导入是**轮换该账号的 TOTP secret**（不是轮换平台 vault key），允许在同一时间步重新显示新 secret 的验证码；旧 secret 的密文被覆盖，但旧 secret 无法从仓库中恢复。
- 新导入新 `(issuer, label)` 生成随机 `account_id` 并在 SQLite 事务中插入；删除账号只按 `account_id` 删除并丢弃内存 reader。

## 4. 已用码不可重用与读码状态机

### 4.1 `TotpReader` / `TotpVault` 的规则

- `TotpReader::show(now_ms)` 计算当前时间步的验证码并开启新的读码轮次；若当前步 `step <= last_used_step`，返回 `ChallengeReplay`（message `code already used, wait for the next one`），即同一码只能完成一次，时钟回拨也不能重开旧码。`show` 会重置当前读码进度（`reading = None` 后重新开始）。
- `hear(digit, now_ms)`：`digit > 9` 拒绝；没有先 `show` 中活动的读码轮次则报错；时间步变化时清除当前轮次并返回 `Expired`；数字不匹配把 `matched` 归零并返回 `Mismatch`；匹配一位返回 `Matched(n)`；完整读完返回 `Complete`，同时记录 `last_used_step = step` 并清除本轮。
- `TotpVault::hear` 在 `complete` 时用条件 SQL 更新 `last_used_step`（`last_used_step IS NULL OR last_used_step < step`），并在完成/错误/过期后移除内存 reader；`mismatch` 会丢弃本轮，需要重新 `show_code` 才能再读；`expired` 也丢弃本轮，Flutter 页面据此重新取码。
- **重启后仍不可重用**：`last_used_step` 是 SQLite 的持久列。`totp_open_vault` 重新打开数据库并恢复每个账号的 `last_used_step`，`show_code` 用 `TotpReader::with_last_used_step` 恢复 spent marker；测试 `used_code_stays_spent_after_reopen` 验证完成一次后重新打开 vault，同一时间步仍返回 `ChallengeReplay`，下一个时间步才可显示新码。重导入会把 `last_used_step` 清空（新 secret 生效）；数据库整文件回滚不在检测范围内。

### 4.2 Flutter 读码页行为

- `TotpPage` 列表从 `StBridge.totpListAccounts()` 读取，点击账号进入 `TotpReadPage`；添加账号只接受粘贴 `otpauth://` URI（经 `totpImportAccount`），删除需确认。
- `TotpReadPage` 加载当前验证码（默认 `StBridge.totpShowCode`，测试可注入 `loadCode`/`hearDigit`），根据 `remainingMs` 显示 `剩余 N 秒`，每秒 Timer 更新本地剩余时间而不调用 FFI；剩余到 0 取消 Timer 并自动重新加载当前码，`dispose` 取消 Timer。刷新失败显示错误文本而不崩溃，页面仍保持可用。
- 读码按钮为 3×3 数字按钮，逐位调用 `StBridge.totpHearDigit`；状态映射：
  - `matched`：显示已匹配位数，提示继续；
  - `complete`：将匹配位数填满并显示 `读取完成`，只表示数字核对完成；
  - `mismatch`：清零并显示 `读错一位，已从头开始`，需重新展示/读码；
  - `expired`：显示过期提示并重新加载验证码；
  - 未知状态：回退显示 `验证状态未知`。
- `readComplete` 时页面没有“已授权/通过/成功”等字样；完成仅代表数字读对了。

## 5. “读码匹配只是有人看到了屏幕”，不是本人授权

- `TotpReader` 源码注释明确：逐位反馈会泄露验证码，因此只应在验证码可见时使用；**匹配证明有人读到了屏幕上的码，不证明是谁**；若用于授权，仍需配以 Face ID 或声纹。
- TOTP 的 `show`/`hear` 只校验时间步、数字匹配和是否重复使用；没有身份认证、生物识别或声纹校验，也没有生成 Gate token 或授权票。即使 `complete`，也只是“读取完成”，不是授权。
- 与 `TotpPolicyStatus` 常量对照（`ffi.rs::get_totp_policy_status`）：
  ```text
  vault_open = state.totp.is_some()
  account_count = 已打开 vault 的账号数；未打开为 0
  red_key_requires_biometric = true
  green_key_requires_voiceprint = true
  production_authorization_enabled = false
  ```
  - 红钥匙需要生物识别、绿钥匙需要声纹的说法**在策略快照字段/常量中成立**，由 `TotpPolicyPage` 只读展示；对应字段为 `red_key_requires_biometric`、`green_key_requires_voiceprint`，策略标签为“红钥匙需要生物识别”“绿钥匙需要声纹”。
  - 这三项是固定策略声明，不随 TOTP 读码完成而改变；`production_authorization_enabled` 始终为 `false`。当前 TOTP 流程没有实际调用 Face ID/生物识别或声纹来执行这两个要求，策略页也明确写着“只读状态，不授权：不打开验证码仓库，也不授予生产授权”。
  - 策略页在桥接/错误/加载中显示 `未接入`/`加载中`，不伪造布尔值；成功时显示 `true`/`false` 与 `account_count`。

## 6. 未完成项与已知缺口

- **相机扫码**：未接入。`totp_page.dart` 只提供粘贴 `otpauth://` 文本的对话框，并明文提示“扫码绑定尚未接入；可先粘贴网站提供的 otpauth:// 链接。”；没有相机预览或二维码解码逻辑。
- **语音数字听写**：未接入。Rust 注释和接口命名为 `hear`/`totpHearDigit`，但 Flutter 读码页目前是手动点击 3×3 数字按钮逐位输入，没有语音采集/ASR 实现。
- **Face ID / 生物识别执行**：未接入 TOTP 读码页。只有策略常量、`TotpPolicyStatus` 字段和 `totp.rs` 注释提到 Face ID/声纹；`complete` 不会触发生物识别，也没有把读码结果转成授权。
- **读码页数字键缺口（代码现状）**：当前 UI 3×3 按钮只有 `1`–`9`，没有 `0` 按钮；而 RFC 6238 测试明确验证了验证码可以包含前导 `0`（如 `081804`）。需要确认后续产品是否补 `0` 键或改用语音听写。
- **vault 加密的检测边界**：删除整个数据库或回滚到旧副本不会由当前 AES-GCM/AAD 检测出来，需要外部锚点；vault key 丢失后当前没有备份/恢复接口。

## 7. 对应验证测试

- `core/soundtitle-core/tests/totp_tests.rs`：RFC 6238 全向量、默认 6 位/30 秒、URI 变体与拒绝、Debug 脱敏、读码完成一次/错误重来/过期、非法输入。
- `core/soundtitle-core/tests/totp_vault_tests.rs`：加密存储与重开、错误 key/跨安装/换行 AAD 拒绝、已用码重启后不可重用、读码状态与错误、重导入轮换 secret、删除、权限与路径限制。
- `core/soundtitle-core/tests/totp_policy_tests.rs`：策略常量固定、锁定/打开/清空后 `production_authorization_enabled == false` 且不产生授权。
