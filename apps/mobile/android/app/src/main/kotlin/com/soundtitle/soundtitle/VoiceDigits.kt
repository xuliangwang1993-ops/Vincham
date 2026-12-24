package com.soundtitle.soundtitle

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.util.Log
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Offline digit recognition for TOTP read-out.
 *
 * Uses the Vosk small Chinese model to recognise spoken digits ("四八二九一三")
 * and converts them to a plain digit string ("482913"). No network.
 */
class VoiceDigits(private val appContext: android.content.Context) {
    companion object { const val SAMPLE_RATE = 16000 }
    private val stopRequested = java.util.concurrent.atomic.AtomicBoolean(false)
    private val digits = StringBuilder()

    fun loadModelDir(): File {
        val dir = File(appContext.filesDir, "vosk-cn")
        if (File(dir, "conf/mfinal.fst").exists() || File(dir, "conf/model.conf").exists()) return dir
        // extract model zip from assets on first use
        val tmp = File(appContext.cacheDir, "vosk-cn.zip")
        appContext.assets.open("vosk-cn.zip").use { ins -> tmp.outputStream().use { ins.copyTo(it) } }
        java.util.zip.ZipInputStream(tmp.inputStream()).use { zip ->
            while (true) {
                val e = zip.nextEntry ?: break
                val target = File(dir, e.name)
                if (e.isDirectory) target.mkdirs() else {
                    target.parentFile?.mkdirs()
                    target.outputStream().use { out -> zip.copyTo(out) }
                }
            }
        }
        tmp.delete()
        return dir
    }

    fun listen(timeoutSeconds: Int = 8): String {
        val modelDir = loadModelDir()
        val model = Model(modelDir.absolutePath)
        val recognizer = Recognizer(model, SAMPLE_RATE.toFloat())
        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val record = AudioRecord(MediaRecorder.AudioSource.MIC, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, 4096))
        try {
            record.startRecording()
            val buf = ByteArray(2048)
            val start = System.currentTimeMillis()
            while (!stopRequested.get() && System.currentTimeMillis() - start < timeoutSeconds * 1000L) {
                val n = record.read(buf, 0, buf.size)
                if (n <= 0) break
                if (recognizer.acceptWaveForm(buf, n)) {
                    val text = extractText(recognizer.result)
                    val d = ChineseDigits.toDigits(text)
                    digits.append(d)
                    if (digits.length >= 6) break
                }
            }
            if (digits.length < 6) digits.append(ChineseDigits.toDigits(extractText(recognizer.finalResult)))
        } finally {
            runCatching { record.stop() }
            runCatching { record.release() }
            runCatching { recognizer.close() }
            runCatching { model.close() }
        }
        return digits.toString()
    }

    fun cancel() { stopRequested.set(true) }

    private fun extractText(json: String): String {
        // Vosk returns {"text":"四八二九一三"} / {"partial":"...","text":"..."}
        val m = Regex("\"text\"\\s*:\\s*\"([^\"]*)\"").find(json)
        return m?.groupValues?.get(1) ?: ""
    }
}

object ChineseDigits {
    private val map = mapOf(
        '零' to '0', '〇' to '0', '一' to '1', '二' to '2', '三' to '3', '四' to '4',
        '五' to '5', '六' to '6', '七' to '7', '八' to '8', '九' to '9'
    )
    private val tens = mapOf(
        "十" to "1", "百" to "1", "千" to "1"
    )
    /** Extract digits spoken as single characters; fall back to compound numbers like "十二" -> 12? TOTP is 6 single digits. */
    fun toDigits(text: String): String {
        val out = StringBuilder()
        for (ch in text) {
            if (ch in '0'..'9') { out.append(ch); continue }
            map[ch]?.let { out.append(it) }
        }
        return out.toString()
    }
}
