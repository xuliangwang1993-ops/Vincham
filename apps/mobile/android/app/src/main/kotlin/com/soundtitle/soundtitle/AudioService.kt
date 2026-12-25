package com.soundtitle.soundtitle

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.audiofx.AcousticEchoCanceler
import android.os.Build
import android.os.IBinder
import android.service.quicksettings.TileService

class AudioService : Service() {
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var activeMode: String = MODE_IDLE

    private val prefs by lazy {
        getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
    }

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                updateSnapshot(listenLabel = getString(R.string.st_state_idle), hint = "音频焦点被占用，已暂停会话")
                releaseAudioRoute()
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                if (activeMode != MODE_IDLE) {
                    configureCommunicationRoute()
                    val label = if (activeMode == MODE_RECORD) getString(R.string.st_state_recording) else getString(R.string.st_state_listening)
                    updateSnapshot(listenLabel = label, hint = "音频焦点已恢复")
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        audioManager = getSystemService(AudioManager::class.java)
        ensureNotificationChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_STOP
        if (action == ACTION_STOP) {
            val reason = intent?.getStringExtra(EXTRA_STOP_REASON) ?: "音频会话已停止"
            stopAndCleanUp(reason)
            return START_NOT_STICKY
        }

        // No Dart/Intent boolean is trusted as Gate authority.
        // Only an active Core-bound enrollment capture session verified by TrustedCaptureBridge
        // may acquire the microphone foreground service; all other starts remain denied until
        // a verified one-time Rust Gate token is wired.
        val boundSessionId = intent?.getStringExtra(EXTRA_CAPTURE_SESSION_ID)
        val isBoundEnrollCapture = action == ACTION_START_ENROLL_CAPTURE &&
            TrustedCaptureBridge.isSessionBound(boundSessionId)
        if (!isBoundEnrollCapture) {
            failAndStop(getString(R.string.st_gate_required_hint))
            return START_NOT_STICKY
        }

        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            failAndStop(getString(R.string.st_mic_denied_hint))
            return START_NOT_STICKY
        }

        val isRecord = action == ACTION_START_RECORD
        activeMode = if (isRecord) MODE_RECORD else MODE_LISTEN
        val statusText = if (isRecord) getString(R.string.st_state_recording) else getString(R.string.st_state_listening)
        val detailText = if (isRecord) {
            "主动录音会话已启动（原始音频与声纹锁隔离）"
        } else {
            "语音监听会话已启动（待 Echo Gate 与声纹校验）"
        }

        val notification = buildNotification(statusText, detailText)
        try {
            // FOREGROUND_SERVICE_TYPE_MICROPHONE was added in API 30 (R) and enforced on API 34+.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (err: SecurityException) {
            failAndStop("无法启动前台麦克风服务：${err.message ?: "请检查权限"}")
            return START_NOT_STICKY
        } catch (err: IllegalStateException) {
            failAndStop("当前系统状态下无法启动前台麦克风服务，请打开主应用重试")
            return START_NOT_STICKY
        }

        val hasFocus = requestVoiceAudioFocus()
        if (!hasFocus) {
            updateSnapshot(listenLabel = statusText, hint = "音频焦点暂未获取，已进入等待状态")
        } else {
            configureCommunicationRoute()
            updateSnapshot(
                listenLabel = if (isRecord) getString(R.string.st_state_idle) else getString(R.string.st_state_listening),
                recordLabel = if (isRecord) getString(R.string.st_state_recording) else "未在录音",
                hint = detailText
            )
        }
        return START_NOT_STICKY
    }

    fun attachEchoCanceler(audioSessionId: Int): Boolean {
        releaseEchoCanceler()
        if (!AcousticEchoCanceler.isAvailable() || audioSessionId <= 0) {
            return false
        }
        return try {
            val aec = AcousticEchoCanceler.create(audioSessionId)
            if (aec != null) {
                aec.enabled = true
                echoCanceler = aec
                true
            } else {
                false
            }
        } catch (ignored: RuntimeException) {
            false
        }
    }

    override fun onDestroy() {
        releaseEchoCanceler()
        releaseAudioRoute()
        abandonVoiceAudioFocus()
        activeMode = MODE_IDLE
        super.onDestroy()
    }

    private fun stopAndCleanUp(reason: String) {
        activeMode = MODE_IDLE
        releaseEchoCanceler()
        releaseAudioRoute()
        abandonVoiceAudioFocus()
        updateSnapshot(
            listenLabel = getString(R.string.st_state_idle),
            recordLabel = "未在录音",
            hint = reason
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun failAndStop(hint: String) {
        activeMode = MODE_IDLE
        releaseEchoCanceler()
        releaseAudioRoute()
        abandonVoiceAudioFocus()
        updateSnapshot(
            listenLabel = getString(R.string.st_state_idle),
            recordLabel = "未在录音",
            hint = hint
        )
        stopSelf()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.st_notif_channel_name),
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = getString(R.string.st_notif_channel_desc)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(title: String, body: String): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(MainActivity.EXTRA_ACTION, MainActivity.ACTION_LOCK_STATUS)
            putExtra(MainActivity.EXTRA_SOURCE, "notification")
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val openAppPending = PendingIntent.getActivity(this, REQ_OPEN_APP, openAppIntent, pendingFlags)

        val stopIntent = Intent(this, AudioService::class.java).apply {
            action = ACTION_STOP
            putExtra(EXTRA_STOP_REASON, "用户已从通知栏停止")
        }
        val stopPending = PendingIntent.getService(this, REQ_STOP_SERVICE, stopIntent, pendingFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("SoundTitle · $title")
            .setContentText(body)
            .setSmallIcon(R.drawable.ic_soundtitle_tile)
            .setContentIntent(openAppPending)
            .addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(this, R.drawable.ic_soundtitle_tile),
                    getString(R.string.st_notif_stop_action),
                    stopPending
                ).build()
            )
            .setOngoing(true)
            .build()
    }

    private fun requestVoiceAudioFocus(): Boolean {
        val manager = getSystemService(AudioManager::class.java) ?: return false
        audioManager = manager
        val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                .setAudioAttributes(attributes)
                .setOnAudioFocusChangeListener(audioFocusListener)
                .build()
            focusRequest = request
            manager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            manager.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_VOICE_CALL,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
            )
        }
        return result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonVoiceAudioFocus() {
        val manager = audioManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = focusRequest ?: return
            manager.abandonAudioFocusRequest(request)
            focusRequest = null
        } else {
            @Suppress("DEPRECATION")
            manager.abandonAudioFocus(audioFocusListener)
        }
    }

    private fun configureCommunicationRoute() {
        val manager = audioManager ?: return
        manager.mode = AudioManager.MODE_IN_COMMUNICATION
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val devices = manager.availableCommunicationDevices
            val preferred = devices.firstOrNull { device ->
                device.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                    device.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                    device.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                    device.type == AudioDeviceInfo.TYPE_BLE_HEADSET
            } ?: devices.firstOrNull { device ->
                device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
            }
            if (preferred != null) {
                manager.setCommunicationDevice(preferred)
            }
        } else {
            @Suppress("DEPRECATION")
            manager.isSpeakerphoneOn = true
        }
    }

    private fun releaseAudioRoute() {
        val manager = audioManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            manager.clearCommunicationDevice()
        } else {
            @Suppress("DEPRECATION")
            manager.isSpeakerphoneOn = false
        }
        manager.mode = AudioManager.MODE_NORMAL
    }

    private fun releaseEchoCanceler() {
        echoCanceler?.release()
        echoCanceler = null
    }

    private fun updateSnapshot(
        listenLabel: String? = null,
        recordLabel: String? = null,
        hint: String
    ) {
        val editor = prefs.edit().putString(MainActivity.KEY_LAST_HINT, hint)
        if (listenLabel != null) {
            editor.putString(MainActivity.KEY_LISTEN_LABEL, listenLabel)
        }
        if (recordLabel != null) {
            editor.putString(MainActivity.KEY_RECORD_LABEL, recordLabel)
        }
        editor.apply()
        SoundTitleWidget.refreshAll(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            TileService.requestListeningState(this, ComponentName(this, SoundTitleTileService::class.java))
        }
    }

    companion object {
        const val ACTION_START_LISTEN = "com.soundtitle.soundtitle.ACTION_START_LISTEN"
        const val ACTION_START_RECORD = "com.soundtitle.soundtitle.ACTION_START_RECORD"
        const val ACTION_START_ENROLL_CAPTURE = "com.soundtitle.soundtitle.action.START_ENROLL_CAPTURE"
        const val EXTRA_CAPTURE_SESSION_ID = "capture_session_id"
        const val ACTION_STOP = "com.soundtitle.soundtitle.ACTION_STOP"
        const val EXTRA_SOURCE = "soundtitle_source"
        const val EXTRA_STOP_REASON = "stop_reason"

        private const val CHANNEL_ID = "soundtitle_audio_session"
        private const val NOTIFICATION_ID = 4201
        private const val REQ_OPEN_APP = 4202
        private const val REQ_STOP_SERVICE = 4203
        private const val MODE_IDLE = "idle"
        private const val MODE_LISTEN = "listen"
        private const val MODE_RECORD = "record"
    }
}
