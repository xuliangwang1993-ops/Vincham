package com.soundtitle.soundtitle

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.service.quicksettings.TileService
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var pendingMicResult: MethodChannel.Result? = null
    private var pendingNotifResult: MethodChannel.Result? = null
    private var pendingActionEvent: Map<String, Any?>? = null

    private val prefs by lazy {
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            handleMethodCall(call, result)
        }

        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    val pending = pendingActionEvent
                    if (pending != null) {
                        events?.success(pending)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCapabilities" -> result.success(
                mapOf(
                    "platform" to "android",
                    "sdkInt" to Build.VERSION.SDK_INT,
                    "supportsForegroundMic" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
                    "supportsRuntimeNotifications" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU),
                    "supportsQuickSettingsTile" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N),
                    "supportsAppShortcuts" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1),
                    "supportsAppWidget" to true,
                    "settingsPathHint" to MIC_SETTINGS_HINT
                )
            )
            "getPermissionState" -> result.success(buildPermissionState())
            "requestMicrophonePermission" -> {
                val explicitUserRetry = call.argument<Boolean>("userInitiated") ?: true
                requestMicrophonePermissionSafe(explicitUserRetry, result)
            }
            "requestNotificationPermission" -> requestNotificationPermissionSafe(result)
            "openAppSettings" -> result.success(openAppSettings())
            "performAction" -> {
                val action = call.argument<String>("action") ?: ""
                val source = call.argument<String>("source") ?: "flutter"
                result.success(handlePlatformAction(action, source))
            }
            "stopAudioService" -> {
                val reason = call.argument<String>("reason") ?: "用户已停止"
                result.success(stopAudioService(reason))
            }
            "consumePendingAction" -> {
                val pending = pendingActionEvent
                pendingActionEvent = null
                result.success(pending)
            }
            "listenDigits" -> {
                Thread {
                    try {
                        val seconds = call.argument<Int>("timeoutSeconds") ?: 8
                        val text = VoiceDigits(applicationContext).listen(seconds)
                        runOnUiThread { result.success(text) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("voice_digits_failed", e.message ?: "voice digit recognition failed", null) }
                    }
                }.start()
            }
            "listenPhrase" -> {
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    result.error("mic_permission_denied", "请先允许使用麦克风", null)
                } else {
                    Thread {
                        try {
                            val seconds = call.argument<Int>("timeoutSeconds") ?: 8
                            val (text, wav) = VoiceDigits(applicationContext).listenPhrase(seconds)
                            runOnUiThread {
                                result.success(mapOf("text" to text, "wav" to wav, "available" to true))
                            }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("listen_phrase_failed", e.message ?: "phrase recognition failed", null) }
                        }
                    }.start()
                }
            }
            "voiceLockSecureRead" -> {
                try {
                    result.success(voiceLockSecureRead())
                } catch (e: Exception) {
                    result.error("voice_lock_store_failed", e.message, null)
                }
            }
            "voiceLockSecureWrite" -> {
                try {
                    voiceLockSecureWrite(call.argument<String>("value") ?: "")
                    result.success(true)
                } catch (e: Exception) {
                    result.error("voice_lock_store_failed", e.message, null)
                }
            }
            "startLockTask" -> {
                try {
                    startLockTask()
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "stopLockTask" -> {
                try {
                    stopLockTask()
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "scanLocalAgents" -> result.success(scanLocalAgents())
            "getTrustedCaptureStatus" -> {
                val bridge = TrustedCaptureBridge(applicationContext) { loadOrCreateVaultKey() }
                result.success(bridge.status())
            }
            "startTrustedEnrollmentCapture" -> {
                val phraseId = call.argument<String>("phraseId") ?: ""
                val roundNumber = call.argument<Int>("roundNumber") ?: 1
                val durationMs = call.argument<Int>("durationMs") ?: 3000
                Thread {
                    val bridge = TrustedCaptureBridge(applicationContext) { loadOrCreateVaultKey() }
                    val response = bridge.captureEnrollmentRound(phraseId, roundNumber, durationMs)
                    runOnUiThread { result.success(response) }
                }.start()
            }
            "getOrCreateVaultKey" -> {
                try {
                    result.success(loadOrCreateVaultKey())
                } catch (error: Exception) {
                    result.error(
                        "vault_key_unavailable",
                        error.message ?: "device vault key is unavailable",
                        null
                    )
                }
            }
            "updateWidgetSnapshot" -> {
                val keyLabel = call.argument<String>("keyColorLabel") ?: "红钥匙"
                val isGreen = call.argument<Boolean>("isGreenKey") ?: false
                val listenLabel = call.argument<String>("listenLabel") ?: "监听关闭"
                val recordLabel = call.argument<String>("recordLabel") ?: "未在录音"
                val hint = call.argument<String>("lastHint") ?: getString(R.string.st_state_default_hint)
                prefs.edit()
                    .putString(KEY_LABEL, keyLabel)
                    .putBoolean(KEY_IS_GREEN, isGreen)
                    .putString(KEY_LISTEN_LABEL, listenLabel)
                    .putString(KEY_RECORD_LABEL, recordLabel)
                    .putString(KEY_LAST_HINT, hint)
                    .apply()
                refreshExternalSurfaces()
                result.success(true)
            }
            "getLastActionFeedback" -> result.success(
                mapOf(
                    "keyColorLabel" to (prefs.getString(KEY_LABEL, "红钥匙") ?: "红钥匙"),
                    "listenLabel" to (prefs.getString(KEY_LISTEN_LABEL, "监听关闭") ?: "监听关闭"),
                    "recordLabel" to (prefs.getString(KEY_RECORD_LABEL, "未在录音") ?: "未在录音"),
                    "lastHint" to (prefs.getString(KEY_LAST_HINT, getString(R.string.st_state_default_hint)) ?: "")
                )
            )
            else -> result.notImplemented()
        }
    }

    @Synchronized
    private fun loadOrCreateVaultKey(): String {
        val vaultPrefs = getSharedPreferences(VAULT_PREFS_NAME, Context.MODE_PRIVATE)
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existingKey = (keyStore.getEntry(VAULT_KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
        val stored = vaultPrefs.getString(VAULT_WRAPPED_KEY, null)
        if (existingKey == null && stored == null) {
            return createVaultKey(vaultPrefs)
        }
        if (existingKey == null || stored == null) {
            // Never silently mint a new key: the stored TOTP vault would stop opening.
            throw IllegalStateException("vault key storage is incomplete")
        }
        val parts = stored.split(":", limit = 2)
        if (parts.size != 2) {
            throw IllegalStateException("vault key blob is invalid")
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            existingKey,
            GCMParameterSpec(128, Base64.decode(parts[0], Base64.DEFAULT))
        )
        val raw = cipher.doFinal(Base64.decode(parts[1], Base64.DEFAULT))
        if (raw.size != 32) {
            raw.fill(0)
            throw IllegalStateException("vault key has an invalid length")
        }
        val encoded = Base64.encodeToString(raw, Base64.NO_WRAP)
        raw.fill(0)
        return encoded
    }

    private fun createVaultKey(vaultPrefs: android.content.SharedPreferences): String {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                VAULT_KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(false)
                .build()
        )
        val key = generator.generateKey()
        val raw = ByteArray(32)
        SecureRandom().nextBytes(raw)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val wrapped = cipher.doFinal(raw)
        val encoded = Base64.encodeToString(raw, Base64.NO_WRAP)
        raw.fill(0)
        val blob = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(wrapped, Base64.NO_WRAP)
        if (!vaultPrefs.edit().putString(VAULT_WRAPPED_KEY, blob).commit()) {
            throw IllegalStateException("vault key could not be stored")
        }
        return encoded
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val action = extractAction(intent) ?: return
        val source = intent.getStringExtra(EXTRA_SOURCE) ?: extractSourceFromUri(intent.data)
        if (action !in ALLOWED_ACTIONS) {
            showFeedback(action = action, ok = false, message = "不支持的系统入口动作: $action")
            return
        }
        // External entries only emit an action request for Flutter/Rust; never bypass Green Key Gate.
        val payload = mapOf<String, Any?>(
            "event" to "action_requested",
            "action" to action,
            "source" to source,
            "requiresGateCheck" to true,
            "gateBypassed" to false,
            "timestampMs" to System.currentTimeMillis()
        )
        pendingActionEvent = payload
        val hint = actionRequestedFeedback(action)
        prefs.edit().putString(KEY_LAST_HINT, hint).apply()
        refreshExternalSurfaces()
        showToast(hint)
        emitEvent(payload)
        intent.removeExtra(EXTRA_ACTION)
    }

    private fun extractAction(intent: Intent): String? {
        val extra = intent.getStringExtra(EXTRA_ACTION)
        if (!extra.isNullOrBlank()) return extra
        val data = intent.data ?: return null
        if (data.scheme == "soundtitle" && data.host == "action") {
            return data.pathSegments.firstOrNull()
        }
        return null
    }

    private fun extractSourceFromUri(uri: Uri?): String {
        return uri?.getQueryParameter("source") ?: "deep_link"
    }

    private fun actionRequestedFeedback(action: String): String {
        return when (action) {
            ACTION_LISTEN -> "已收到监听请求，等待权限与 Gate 校验"
            ACTION_RECORD -> "已收到录音请求，等待权限与 Gate 校验"
            ACTION_LOCK_STATUS -> "正在查看声纹锁与 Gate 状态"
            else -> "等待主应用处理"
        }
    }

    private fun handlePlatformAction(
        action: String,
        source: String
    ): Map<String, Any?> {
        if (action !in ALLOWED_ACTIONS) {
            val msg = "无效动作: $action"
            showFeedback(action, false, msg)
            return mapOf(
                "ok" to false,
                "action" to action,
                "code" to "invalid_action",
                "message" to msg,
                "retryable" to false,
                "gateBypassed" to false
            )
        }

        if (action == ACTION_LOCK_STATUS) {
            val keyLabel = prefs.getString(KEY_LABEL, "红钥匙") ?: "红钥匙"
            val listenLabel = prefs.getString(KEY_LISTEN_LABEL, "监听关闭") ?: "监听关闭"
            val msg = "当前锁状态：$keyLabel · $listenLabel"
            showFeedback(action, true, msg)
            return mapOf(
                "ok" to true,
                "action" to action,
                "status" to "displayed",
                "message" to msg,
                "gateBypassed" to false
            )
        }

        if (action == ACTION_LISTEN || action == ACTION_RECORD) {
            val msg = getString(R.string.st_gate_required_hint)
            showFeedback(action, false, msg)
            return mapOf(
                "ok" to false,
                "action" to action,
                "code" to "gate_required",
                "message" to msg,
                "requiresGateCheck" to true,
                "gateBypassed" to false
            )
        }

        if (!hasMicPermission()) {
            val msg = getString(R.string.st_mic_denied_hint)
            showFeedback(action, false, msg)
            return mapOf(
                "ok" to false,
                "action" to action,
                "code" to "mic_permission_denied",
                "message" to msg,
                "needsSettings" to true,
                "settingsPathHint" to MIC_SETTINGS_HINT,
                "gateBypassed" to false
            )
        }

        val msg = getString(R.string.st_gate_required_hint)
        showFeedback(action, false, msg)
        return mapOf(
            "ok" to false,
            "action" to action,
            "code" to "gate_required",
            "message" to msg,
            "requiresGateCheck" to true,
            "gateBypassed" to false
        )

        /* Native service launch is intentionally disabled until a trusted one-time
         * Rust-issued authorization token is integrated. Platform intents only queue requests.
         */

    }


    private fun scanLocalAgents(): List<Map<String, String>> {
        val out = ArrayList<Map<String, String>>()
        try {
            val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val apps = packageManager.queryIntentActivities(intent, 0)
            for (ri in apps) {
                val pkg = ri.activityInfo.packageName
                val label = ri.loadLabel(packageManager).toString()
                out.add(mapOf("packageName" to pkg, "label" to label))
            }
        } catch (_: Exception) { }
        return out
    }

    private fun stopAudioService(reason: String): Map<String, Any?> {
        val stopIntent = Intent(this, AudioService::class.java).apply {
            action = AudioService.ACTION_STOP
            putExtra(AudioService.EXTRA_STOP_REASON, reason)
        }
        stopService(stopIntent)
        prefs.edit()
            .putString(KEY_LISTEN_LABEL, getString(R.string.st_state_idle))
            .putString(KEY_RECORD_LABEL, "未在录音")
            .putString(KEY_LAST_HINT, reason)
            .apply()
        refreshExternalSurfaces()
        showToast(reason)
        return mapOf("ok" to true, "message" to reason)
    }

    private fun hasMicPermission(): Boolean {
        return checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            val nm = getSystemService(NotificationManager::class.java)
            return nm?.areNotificationsEnabled() ?: true
        }
        return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
    }

    private fun buildPermissionState(): Map<String, Any?> {
        val micGranted = hasMicPermission()
        val micRequested = prefs.getBoolean(KEY_MIC_REQUESTED_ONCE, false)
        val micStatus = when {
            micGranted -> "granted"
            micRequested && !shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> "permanently_denied"
            micRequested -> "denied"
            else -> "not_determined"
        }
        val notifGranted = hasNotificationPermission()
        val notifRequested = prefs.getBoolean(KEY_NOTIF_REQUESTED_ONCE, false)
        val notifStatus = when {
            Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU -> if (notifGranted) "granted" else "disabled_in_settings"
            notifGranted -> "granted"
            notifRequested && !shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS) -> "permanently_denied"
            notifRequested -> "denied"
            else -> "not_determined"
        }
        return mapOf(
            "microphone" to micStatus,
            "microphoneNeedsSettings" to (micStatus == "permanently_denied" || micStatus == "denied"),
            "microphoneSettingsHint" to MIC_SETTINGS_HINT,
            "notifications" to notifStatus,
            "notificationsNeedsSettings" to !notifGranted,
            "notificationsSettingsHint" to NOTIF_SETTINGS_HINT
        )
    }

    private fun requestMicrophonePermissionSafe(userInitiated: Boolean, result: MethodChannel.Result) {
        if (hasMicPermission()) {
            result.success(buildPermissionState())
            return
        }
        val requestedOnce = prefs.getBoolean(KEY_MIC_REQUESTED_ONCE, false)
        val showRationale = shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO)
        // Prevent repeated permission prompt loops when already denied.
        if (requestedOnce && (!showRationale || !userInitiated)) {
            val state = buildPermissionState().toMutableMap()
            state["promptShown"] = false
            state["message"] = getString(R.string.st_mic_denied_hint)
            showFeedback(ACTION_LISTEN, false, getString(R.string.st_mic_denied_hint))
            result.success(state)
            return
        }
        if (pendingMicResult != null) {
            val state = buildPermissionState().toMutableMap()
            state["promptShown"] = false
            state["message"] = "权限请求进行中"
            result.success(state)
            return
        }
        prefs.edit().putBoolean(KEY_MIC_REQUESTED_ONCE, true).apply()
        pendingMicResult = result
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC_PERMISSION)
    }

    private fun requestNotificationPermissionSafe(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || hasNotificationPermission()) {
            result.success(buildPermissionState())
            return
        }
        val requestedOnce = prefs.getBoolean(KEY_NOTIF_REQUESTED_ONCE, false)
        if (requestedOnce && !shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)) {
            val state = buildPermissionState().toMutableMap()
            state["promptShown"] = false
            state["message"] = getString(R.string.st_notif_denied_hint)
            result.success(state)
            return
        }
        if (pendingNotifResult != null) {
            val state = buildPermissionState().toMutableMap()
            state["promptShown"] = false
            result.success(state)
            return
        }
        prefs.edit().putBoolean(KEY_NOTIF_REQUESTED_ONCE, true).apply()
        pendingNotifResult = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIF_PERMISSION)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            REQ_MIC_PERMISSION -> {
                val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
                val state = buildPermissionState().toMutableMap()
                state["promptShown"] = true
                if (!granted) {
                    state["message"] = getString(R.string.st_mic_denied_hint)
                    showFeedback(ACTION_LISTEN, false, getString(R.string.st_mic_denied_hint))
                }
                emitEvent(mapOf("event" to "permission_changed", "permission" to "microphone", "granted" to granted))
                pendingMicResult?.success(state)
                pendingMicResult = null
            }
            REQ_NOTIF_PERMISSION -> {
                val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
                val state = buildPermissionState().toMutableMap()
                state["promptShown"] = true
                if (!granted) {
                    state["message"] = getString(R.string.st_notif_denied_hint)
                }
                emitEvent(mapOf("event" to "permission_changed", "permission" to "notifications", "granted" to granted))
                pendingNotifResult?.success(state)
                pendingNotifResult = null
            }
        }
    }

    private fun openAppSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", packageName, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (ignored: RuntimeException) {
            showToast(MIC_SETTINGS_HINT)
            false
        }
    }

    private fun showFeedback(action: String, ok: Boolean, message: String) {
        prefs.edit().putString(KEY_LAST_HINT, message).apply()
        refreshExternalSurfaces()
        showToast(message)
        emitEvent(
            mapOf(
                "event" to "action_feedback",
                "action" to action,
                "ok" to ok,
                "message" to message,
                "timestampMs" to System.currentTimeMillis()
            )
        )
    }

    private fun refreshExternalSurfaces() {
        SoundTitleWidget.refreshAll(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            TileService.requestListeningState(this, ComponentName(this, SoundTitleTileService::class.java))
        }
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(payload)
        }
    }

    private fun showToast(message: String) {
        mainHandler.post {
            Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        }
    }

    // Gate voice lock record: encrypted with a dedicated Android Keystore key.
    private fun voiceLockKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getEntry(VOICE_LOCK_KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                VOICE_LOCK_KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    private fun voiceLockSecureRead(): String? {
        val blob = getSharedPreferences(VAULT_PREFS_NAME, Context.MODE_PRIVATE)
            .getString(VOICE_LOCK_RECORD, null) ?: return null
        val parts = blob.split(":", limit = 2)
        if (parts.size != 2) return null
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, voiceLockKey(), GCMParameterSpec(128, Base64.decode(parts[0], Base64.DEFAULT)))
        return String(cipher.doFinal(Base64.decode(parts[1], Base64.DEFAULT)), Charsets.UTF_8)
    }

    private fun voiceLockSecureWrite(value: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, voiceLockKey())
        val blob = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(cipher.doFinal(value.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
        if (!getSharedPreferences(VAULT_PREFS_NAME, Context.MODE_PRIVATE).edit().putString(VOICE_LOCK_RECORD, blob).commit()) {
            throw IllegalStateException("voice lock record could not be stored")
        }
    }

    companion object {
        const val METHOD_CHANNEL = "com.soundtitle.soundtitle/platform"
        const val EVENT_CHANNEL = "com.soundtitle.soundtitle/platform_events"
        const val PREFS_NAME = "soundtitle_platform_state"
        const val VAULT_PREFS_NAME = "soundtitle_secure_store"
        const val VAULT_WRAPPED_KEY = "totp_vault_key_v1"
        const val VAULT_KEY_ALIAS = "soundtitle.totp.vault.key.v1"
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val VOICE_LOCK_KEY_ALIAS = "soundtitle.gate.voice.lock.key.v1"
        const val VOICE_LOCK_RECORD = "gate_voice_lock_record_v1"

        const val ACTION_PLATFORM_COMMAND = "com.soundtitle.soundtitle.ACTION_PLATFORM_COMMAND"
        const val EXTRA_ACTION = "soundtitle_action"
        const val EXTRA_SOURCE = "soundtitle_source"

        const val ACTION_LISTEN = "listen"
        const val ACTION_RECORD = "record"
        const val ACTION_LOCK_STATUS = "lock_status"
        private val ALLOWED_ACTIONS = setOf(ACTION_LISTEN, ACTION_RECORD, ACTION_LOCK_STATUS)

        const val KEY_LABEL = "key_color_label"
        const val KEY_IS_GREEN = "key_is_green"
        const val KEY_LISTEN_LABEL = "listen_label"
        const val KEY_RECORD_LABEL = "record_label"
        const val KEY_LAST_HINT = "last_hint"
        private const val KEY_MIC_REQUESTED_ONCE = "mic_permission_requested_once"
        private const val KEY_NOTIF_REQUESTED_ONCE = "notif_permission_requested_once"

        const val MIC_SETTINGS_HINT = "系统设置 > 应用 > SoundTitle > 权限 > 麦克风"
        const val NOTIF_SETTINGS_HINT = "系统设置 > 应用 > SoundTitle > 通知"

        private const val REQ_MIC_PERMISSION = 4101
        private const val REQ_NOTIF_PERMISSION = 4102
    }
}
