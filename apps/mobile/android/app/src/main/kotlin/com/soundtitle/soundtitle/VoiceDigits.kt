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

    /**
     * Offline free-text recognition for the gate voice lock.
     * Returns the raw recognised text (not converted to digits) and the
     * 16 kHz mono PCM16 WAV of what was recorded, for a voiceprint check.
     * Stops early after an utterance followed by ~1.2 s of silence.
     */
    fun listenPhrase(timeoutSeconds: Int = 8): Pair<String, ByteArray> {
        val modelDir = loadModelDir()
        val model = Model(modelDir.absolutePath)
        val recognizer = Recognizer(model, SAMPLE_RATE.toFloat())
        val pcm = java.io.ByteArrayOutputStream()
        val parts = mutableListOf<String>()
        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val record = AudioRecord(MediaRecorder.AudioSource.MIC, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, 4096))
        try {
            record.startRecording()
            val buf = ByteArray(2048)
            val start = System.currentTimeMillis()
            var lastVoice = start
            var heardSomething = false
            while (!stopRequested.get() && System.currentTimeMillis() - start < timeoutSeconds * 1000L) {
                val n = record.read(buf, 0, buf.size)
                if (n <= 0) break
                pcm.write(buf, 0, n)
                var sum = 0.0
                var i = 0
                while (i + 1 < n) {
                    val s = ((buf[i + 1].toInt() shl 8) or (buf[i].toInt() and 0xff)).toShort().toInt()
                    sum += (s * s).toDouble()
                    i += 2
                }
                val rms = Math.sqrt(sum / maxOf(1, n / 2))
                if (rms > 600) {
                    heardSomething = true
                    lastVoice = System.currentTimeMillis()
                }
                if (recognizer.acceptWaveForm(buf, n)) {
                    val text = extractText(recognizer.result).trim()
                    if (text.isNotEmpty()) parts.add(text)
                }
                if (heardSomething && System.currentTimeMillis() - lastVoice > 1200 && System.currentTimeMillis() - start > 1500) break
            }
            val tail = extractText(recognizer.finalResult).trim()
            if (tail.isNotEmpty()) parts.add(tail)
        } finally {
            runCatching { record.stop() }
            runCatching { record.release() }
            runCatching { recognizer.close() }
            runCatching { model.close() }
        }
        return Pair(parts.joinToString(""), wavFromPcm(pcm.toByteArray()))
    }

    private fun wavFromPcm(pcm: ByteArray): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        fun le32(v: Int) = byteArrayOf((v and 0xff).toByte(), ((v shr 8) and 0xff).toByte(), ((v shr 16) and 0xff).toByte(), ((v shr 24) and 0xff).toByte())
        fun le16(v: Int) = byteArrayOf((v and 0xff).toByte(), ((v shr 8) and 0xff).toByte())
        out.write("RIFF".toByteArray()); out.write(le32(36 + pcm.size)); out.write("WAVE".toByteArray())
        out.write("fmt ".toByteArray()); out.write(le32(16)); out.write(le16(1)); out.write(le16(1))
        out.write(le32(SAMPLE_RATE)); out.write(le32(SAMPLE_RATE * 2)); out.write(le16(2)); out.write(le16(16))
        out.write("data".toByteArray()); out.write(le32(pcm.size)); out.write(pcm)
        return out.toByteArray()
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
