package `in`.moops.stride.location

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * Spoken run updates through the phone's own text-to-speech engine. No
 * permission is needed. While speaking, other audio (music, podcasts) is
 * lowered via transient "may duck" audio focus, and restored afterwards.
 * The app's foreground service keeps the process alive, so this works with
 * the screen locked.
 *
 * Dart drives it over `stride/speech`:
 * - `prepare(languageTag)` → the tag actually used: the requested language,
 *   "en" when that voice isn't installed, or null if speech is unavailable.
 * - `speak({text, headphonesOnly})` → queues an utterance, unless other
 *   audio refuses to make room (a call) or, with `headphonesOnly`, no
 *   headphones are connected. Returns whether it was queued.
 * - `stop()` → drops anything queued and releases audio focus.
 * - `release()` → frees the speech engine once anything queued has been
 *   said (after a run); the next `prepare` starts it again.
 */
class StrideSpeech(private val context: Context) : MethodChannel.MethodCallHandler {
    private var tts: TextToSpeech? = null
    private var ready = false
    private var failed = false
    private val pendingPrepare = mutableListOf<Pair<String, MethodChannel.Result>>()
    private var focusRequest: AudioFocusRequest? = null
    private var pendingUtterances = 0
    private var legacyFocus = false
    private var releaseWhenIdle = false

    /** Bumped on shutdown, so a late init callback from a released engine is ignored. */
    private var generation = 0

    private val audioManager: AudioManager
        get() = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private val attributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepare" -> prepare(call.arguments as? String ?: "en", result)
            "speak" -> {
                val args = call.arguments as? Map<*, *>
                val text = args?.get("text") as? String
                val headphonesOnly = args?.get("headphonesOnly") == true
                result.success(text != null && (!headphonesOnly || headphonesConnected()) && speak(text))
            }
            "stop" -> {
                tts?.stop()
                pendingUtterances = 0
                abandonFocus()
                result.success(true)
            }
            "release" -> {
                // Let the finish summary play out, then let the engine go.
                if (pendingUtterances == 0) shutdown() else releaseWhenIdle = true
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun prepare(tag: String, result: MethodChannel.Result) {
        releaseWhenIdle = false
        if (failed) {
            result.success(null)
            return
        }
        if (ready) {
            result.success(applyLanguage(tag))
            return
        }
        pendingPrepare.add(tag to result)
        if (tts != null) return // Still starting up.
        val gen = generation
        tts = TextToSpeech(context) { status ->
            if (gen != generation) return@TextToSpeech
            ready = status == TextToSpeech.SUCCESS
            failed = !ready
            if (ready) {
                tts?.setAudioAttributes(attributes)
                tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) {}
                    override fun onDone(utteranceId: String?) = finished()
                    @Deprecated("Deprecated in Java")
                    override fun onError(utteranceId: String?) = finished()
                    override fun onError(utteranceId: String?, errorCode: Int) = finished()
                })
            } else {
                Log.w("StrideSpeech", "Text-to-speech unavailable (status $status)")
            }
            val waiting = pendingPrepare.toList()
            pendingPrepare.clear()
            for ((t, r) in waiting) r.success(if (ready) applyLanguage(t) else null)
        }
    }

    /** Sets the voice; returns the tag in use, falling back to English. */
    private fun applyLanguage(tag: String): String? {
        val engine = tts ?: return null
        fun usable(locale: Locale): Boolean {
            val r = engine.setLanguage(locale)
            return r != TextToSpeech.LANG_MISSING_DATA && r != TextToSpeech.LANG_NOT_SUPPORTED
        }
        if (usable(Locale.forLanguageTag(tag))) return tag
        if (usable(Locale.ENGLISH)) return "en"
        return null
    }

    private fun speak(text: String): Boolean {
        val engine = tts
        if (!ready || engine == null) return false
        // A call or another app's exclusive audio: stay quiet rather than
        // talk over it (the haptic still marks the split).
        if (!requestFocus()) return false
        pendingUtterances++
        val id = "stride-${System.nanoTime()}"
        val queued = engine.speak(text, TextToSpeech.QUEUE_ADD, Bundle(), id) == TextToSpeech.SUCCESS
        if (!queued) finished()
        return queued
    }

    /** Called on the engine's thread when an utterance ends either way. */
    private fun finished() {
        android.os.Handler(context.mainLooper).post {
            pendingUtterances = (pendingUtterances - 1).coerceAtLeast(0)
            if (pendingUtterances == 0) {
                abandonFocus()
                if (releaseWhenIdle) shutdown()
            }
        }
    }

    /** True if focus is held (already, or granted now). */
    private fun requestFocus(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (focusRequest != null) return true
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                .setAudioAttributes(attributes)
                .build()
            if (audioManager.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
            focusRequest = request
            return true
        } else {
            if (legacyFocus) return true
            @Suppress("DEPRECATION")
            val r = audioManager.requestAudioFocus(null, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            legacyFocus = r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            return legacyFocus
        }
    }

    private fun abandonFocus() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            focusRequest = null
        } else if (legacyFocus) {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(null)
            legacyFocus = false
        }
    }

    /** Wired, USB or Bluetooth headphones (or a headset) are connected. */
    private fun headphonesConnected(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            @Suppress("DEPRECATION")
            return audioManager.isWiredHeadsetOn || audioManager.isBluetoothA2dpOn
        }
        val types = mutableSetOf(
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) types.add(AudioDeviceInfo.TYPE_USB_HEADSET)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) types.add(AudioDeviceInfo.TYPE_BLE_HEADSET)
        return audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in types }
    }

    fun shutdown() {
        generation++
        releaseWhenIdle = false
        pendingUtterances = 0
        abandonFocus()
        tts?.shutdown()
        tts = null
        ready = false
        // A prepare still waiting for the engine gets "no speech".
        val waiting = pendingPrepare.toList()
        pendingPrepare.clear()
        for ((_, r) in waiting) r.success(null)
    }
}
