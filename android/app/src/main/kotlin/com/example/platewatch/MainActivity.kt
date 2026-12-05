package com.example.platewatch

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.speech.tts.TextToSpeech
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.sin

class MainActivity : FlutterActivity(), TextToSpeech.OnInitListener {
    companion object {
        private const val CHANNEL = "com.example.platewatch/alarm"
        private const val SECURE_CONFIG_CHANNEL = "com.example.platewatch/secure_config"
        private const val LOCAL_DB_CHANNEL = "com.example.platewatch/local_db"
        private const val PREFS_NAME = "platewatch_secure_cfg"
        private const val KEY_BASE_URL = "base_url"
        private const val KEY_API_KEY_ENC = "api_key_enc"
        private const val KEY_API_KEY_IV = "api_key_iv"
        private const val KEYSTORE_ALIAS = "platewatch_cfg_aes_v1"
        private const val SAMPLE_RATE = 44100
    }

    private val alarmLock = Any()
    private val dbExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val localDb by lazy { LocalParkingDb(applicationContext) }
    @Volatile
    private var playing = false
    private var alarmThread: Thread? = null
    private var activeTrack: AudioTrack? = null

    private var tts: TextToSpeech? = null
    @Volatile
    private var ttsReady = false
    private var pendingSpeech: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (tts == null) {
            tts = TextToSpeech(applicationContext, this)
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAlarm" -> {
                        stopSpeaking()
                        startAlarm()
                        result.success(true)
                    }
                    "stopAlarm" -> {
                        stopAlarm()
                        result.success(true)
                    }
                    "playWarningBeep" -> {
                        playWarningBeep()
                        result.success(true)
                    }
                    "speakWarning" -> {
                        val text = call.argument<String>("text")
                            ?: "Wajah anda tertutup, mohon untuk diperlihatkan wajahnya"
                        speakText(text)
                        result.success(true)
                    }
                    "stopSpeaking" -> {
                        stopSpeaking()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_CONFIG_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "loadConfig" -> {
                        try {
                            result.success(loadSecureConfig())
                        } catch (e: Throwable) {
                            result.error("CONFIG_LOAD_ERROR", e.message ?: "Failed to load config", null)
                        }
                    }
                    "saveConfig" -> {
                        try {
                            val baseUrl = call.argument<String>("baseUrl")
                            val apiKey = call.argument<String>("apiKey")
                            saveSecureConfig(baseUrl, apiKey)
                            result.success(true)
                        } catch (e: Throwable) {
                            result.error("CONFIG_SAVE_ERROR", e.message ?: "Failed to save config", null)
                        }
                    }
                    "clearConfig" -> {
                        try {
                            getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                                .edit()
                                .clear()
                                .apply()
                            result.success(true)
                        } catch (e: Throwable) {
                            result.error("CONFIG_CLEAR_ERROR", e.message ?: "Failed to clear config", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LOCAL_DB_CHANNEL)
            .setMethodCallHandler { call, result ->
                val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                when (call.method) {
                    "loadAll" -> runDbTask(result) { localDb.loadAll() }
                    "insertEntry" -> runDbTask(result) { localDb.insertEntry(args) }
                    "completeExit" -> runDbTask(result) { localDb.completeExit(args) }
                    "insertRejected" -> runDbTask(result) { localDb.insertRejected(args) }
                    "persistSnapshot" -> runDbTask(result) {
                        val src = args["source_path"] as? String ?: ""
                        localDb.persistSnapshot(src)
                    }
                    "clearAll" -> runDbTask(result) {
                        localDb.clearAll()
                        true
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun runDbTask(result: MethodChannel.Result, block: () -> Any?) {
        dbExecutor.execute {
            try {
                val out = block()
                runOnUiThread { result.success(out) }
            } catch (e: Throwable) {
                runOnUiThread {
                    result.error("LOCAL_DB_ERROR", e.message ?: "Database error", null)
                }
            }
        }
    }

    private fun getOrCreateAesKey(): SecretKey {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            throw IllegalStateException("Android API < 23 tidak mendukung Keystore AES-GCM")
        }
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(KEYSTORE_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun encryptSecret(plainText: String): Pair<String, String> {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateAesKey())
        val iv = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val enc = cipher.doFinal(plainText.toByteArray(StandardCharsets.UTF_8))
        return Pair(iv, Base64.encodeToString(enc, Base64.NO_WRAP))
    }

    private fun decryptSecret(ivB64: String, encB64: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val iv = Base64.decode(ivB64, Base64.NO_WRAP)
        val enc = Base64.decode(encB64, Base64.NO_WRAP)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateAesKey(), GCMParameterSpec(128, iv))
        val plain = cipher.doFinal(enc)
        return String(plain, StandardCharsets.UTF_8)
    }

    private fun saveSecureConfig(baseUrl: String?, apiKey: String?) {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val editor = prefs.edit()
        val cleanUrl = baseUrl?.trim().orEmpty()
        if (cleanUrl.isNotEmpty()) {
            editor.putString(KEY_BASE_URL, cleanUrl)
        }
        val cleanKey = apiKey?.trim().orEmpty()
        if (cleanKey.isNotEmpty()) {
            val (iv, enc) = encryptSecret(cleanKey)
            editor.putString(KEY_API_KEY_IV, iv)
            editor.putString(KEY_API_KEY_ENC, enc)
        } else {
            editor.remove(KEY_API_KEY_IV)
            editor.remove(KEY_API_KEY_ENC)
        }
        editor.apply()
    }

    private fun loadSecureConfig(): Map<String, String?> {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val baseUrl = prefs.getString(KEY_BASE_URL, null)
        val iv = prefs.getString(KEY_API_KEY_IV, null)
        val enc = prefs.getString(KEY_API_KEY_ENC, null)
        var apiKey: String? = null
        if (!iv.isNullOrBlank() && !enc.isNullOrBlank()) {
            apiKey = try {
                decryptSecret(iv, enc)
            } catch (_: Throwable) {
                prefs.edit().remove(KEY_API_KEY_IV).remove(KEY_API_KEY_ENC).apply()
                null
            }
        }
        return mapOf(
            "baseUrl" to baseUrl,
            "apiKey" to apiKey,
        )
    }

    override fun onInit(status: Int) {
        if (status != TextToSpeech.SUCCESS) return
        val engine = tts ?: return
        try {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            engine.setAudioAttributes(attrs)
            val idLocale = Locale("id", "ID")
            val res = engine.setLanguage(idLocale)
            if (res == TextToSpeech.LANG_MISSING_DATA || res == TextToSpeech.LANG_NOT_SUPPORTED) {
                engine.setLanguage(Locale.getDefault())
            }
            engine.setSpeechRate(0.96f)
            engine.setPitch(1.04f)
            ttsReady = true
            pendingSpeech?.let {
                pendingSpeech = null
                speakText(it)
            }
        } catch (_: Throwable) {
        }
    }

    private fun speakText(text: String) {
        if (playing) return
        val engine = tts ?: return
        if (!ttsReady) {
            pendingSpeech = text
            return
        }
        try {
            engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "platewatch_face_warn")
        } catch (_: Throwable) {
        }
    }

    private fun stopSpeaking() {
        pendingSpeech = null
        try {
            tts?.stop()
        } catch (_: Throwable) {
        }
    }

    private fun buildAlarmTrack(minBufBytes: Int): AudioTrack {
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(SAMPLE_RATE)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        return AudioTrack(
            attrs,
            format,
            minBufBytes,
            AudioTrack.MODE_STREAM,
            AudioManager.AUDIO_SESSION_ID_GENERATE,
        )
    }

    private fun synthTone(freqHz: Double, durationMs: Int, amplitude: Double = 0.85): ShortArray {
        val count = (SAMPLE_RATE * durationMs) / 1000
        val samples = ShortArray(count)
        val fadeSamples = (SAMPLE_RATE * 10) / 1000
        for (i in 0 until count) {
            val env = when {
                i < fadeSamples -> i.toDouble() / fadeSamples
                i > count - fadeSamples -> (count - i).toDouble() / fadeSamples
                else -> 1.0
            }
            val v = sin(2.0 * PI * freqHz * i / SAMPLE_RATE) * amplitude * env
            samples[i] = (v * Short.MAX_VALUE).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return samples
    }

    private fun startAlarm() {
        synchronized(alarmLock) {
            if (playing) return
            playing = true
            alarmThread = thread(isDaemon = true, name = "PlateWatchAlarmThread") {
                val minBuf = AudioTrack.getMinBufferSize(
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                ).coerceAtLeast(4096)

                var track: AudioTrack? = null
                try {
                    track = buildAlarmTrack(minBuf)
                    if (track.state != AudioTrack.STATE_INITIALIZED) {
                        track.release()
                        playing = false
                        return@thread
                    }
                    synchronized(alarmLock) { activeTrack = track }
                    val lowTone = synthTone(880.0, 260, 0.90)
                    val highTone = synthTone(1320.0, 260, 0.90)
                    track.play()

                    while (playing) {
                        if (!playing) break
                        track.write(highTone, 0, highTone.size)
                        if (!playing) break
                        track.write(lowTone, 0, lowTone.size)
                    }
                } catch (_: Throwable) {
                    playing = false
                } finally {
                    try {
                        track?.pause()
                        track?.flush()
                        track?.stop()
                    } catch (_: Throwable) {
                    }
                    try {
                        track?.release()
                    } catch (_: Throwable) {
                    }
                    synchronized(alarmLock) {
                        if (activeTrack === track) activeTrack = null
                    }
                }
            }
        }
    }

    private fun stopAlarm() {
        val threadToJoin: Thread?
        synchronized(alarmLock) {
            playing = false
            threadToJoin = alarmThread
            alarmThread = null
            try {
                activeTrack?.pause()
                activeTrack?.flush()
            } catch (_: Throwable) {
            }
        }
        try {
            threadToJoin?.join(400)
        } catch (_: Throwable) {
        }
    }

    private fun playWarningBeep() {
        thread(isDaemon = true, name = "PlateWatchWarnBeep") {
            val minBuf = AudioTrack.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            ).coerceAtLeast(4096)
            var track: AudioTrack? = null
            try {
                track = buildAlarmTrack(minBuf)
                if (track.state != AudioTrack.STATE_INITIALIZED) {
                    track.release()
                    return@thread
                }
                val beep = synthTone(740.0, 120, 0.70)
                val gap = ShortArray((SAMPLE_RATE * 60) / 1000)
                track.play()
                track.write(beep, 0, beep.size)
                track.write(gap, 0, gap.size)
                track.write(beep, 0, beep.size)
                Thread.sleep(360)
            } catch (_: Throwable) {
            } finally {
                try {
                    track?.stop()
                    track?.release()
                } catch (_: Throwable) {
                }
            }
        }
    }

    override fun onDestroy() {
        stopAlarm()
        try {
            dbExecutor.shutdown()
            localDb.close()
        } catch (_: Throwable) {
        }
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Throwable) {
        }
        tts = null
        super.onDestroy()
    }
}
