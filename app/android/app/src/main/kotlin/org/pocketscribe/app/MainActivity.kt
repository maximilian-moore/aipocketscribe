package org.pocketscribe.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.AppOpsManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * The app's only Android entry point, plus one diagnostic.
 *
 * The diagnostic exists because the recording bug that cost this project
 * several rounds could not be told apart from the outside: "nothing was
 * recorded" is what the app says whether the microphone is muted by the
 * system, routed to a Bluetooth accessory that is not delivering, refused by
 * the audio HAL, or working perfectly while the Flutter audio plugin is
 * wedged. Those have four different fixes and only some of them are ours.
 *
 * [MIC_CHECK_CHANNEL] opens `AudioRecord` directly — no `record` plugin, no
 * Dart audio code, nothing this repository could have broken — and reports
 * what it saw. If this hears audio and the app does not, the bug is ours. If
 * this hears nothing, it is the phone, and no change to the Dart side will
 * help.
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val MIC_CHECK_CHANNEL = "org.pocketscribe.app/mic_check"
        private const val EXTERNAL_URL_CHANNEL = "org.pocketscribe.app/external_url"

        /** Matches the capture the app actually asks for (MA-ADR-04). */
        private const val SAMPLE_RATE = 16000

        /** How long to listen for. Long enough to speak a word into. */
        private const val LISTEN_MS = 2000L
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MIC_CHECK_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "run" -> runCheck(result)
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EXTERNAL_URL_CHANNEL
        ).setMethodCallHandler { call, result ->
            if (call.method != "openUrl") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val raw = call.argument<String>("url")
            val uri = raw?.let { Uri.parse(it) }
            val scheme = uri?.scheme?.lowercase()
            if (uri == null || (scheme != "http" && scheme != "https")) {
                result.success(false)
                return@setMethodCallHandler
            }
            try {
                startActivity(Intent(Intent.ACTION_VIEW, uri))
                result.success(true)
            } catch (e: ActivityNotFoundException) {
                result.success(false)
            }
        }
    }

    /**
     * Runs the check off the main thread and answers on it.
     *
     * The capture below blocks for [LISTEN_MS], and a method channel result
     * must be delivered on the main thread — so the work goes to a plain
     * thread and the answer is posted back. Blocking the main thread here
     * would freeze the UI for exactly as long as the check takes, which on a
     * phone with a genuinely stuck microphone is the worst possible moment
     * for the app to stop drawing.
     */
    private fun runCheck(result: MethodChannel.Result) {
        val main = Handler(Looper.getMainLooper())
        Thread {
            val report: Map<String, Any?> = try {
                collect()
            } catch (e: Throwable) {
                // Reported rather than thrown. A diagnostic that crashes tells
                // the user less than one that says what went wrong.
                mapOf(
                    "error" to (e.message ?: e.toString()),
                    "errorType" to e.javaClass.simpleName
                )
            }
            main.post { result.success(report) }
        }.apply {
            name = "PsMicCheck"
            isDaemon = true
        }.start()
    }

    private fun collect(): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()

        out["device"] = "${Build.MANUFACTURER} ${Build.MODEL}"
        out["android"] = Build.VERSION.RELEASE
        out["sdkInt"] = Build.VERSION.SDK_INT

        // Two different questions, and the pair is the point. The permission
        // is what the user granted; the app-op is what the system is actually
        // honouring. They come apart when something is muting the app —
        // granted permission, denied op, frames of digital silence — and that
        // gap is invisible from Dart.
        out["permissionGranted"] = checkSelfPermission(
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        out["appOp"] = appOpState()

        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        out["audioMode"] = audio.mode
        @Suppress("DEPRECATION")
        out["bluetoothScoOn"] = audio.isBluetoothScoOn
        out["microphoneMute"] = audio.isMicrophoneMute
        out["inputs"] = inputDevices(audio)

        out.putAll(capture())
        return out
    }

    private fun appOpState(): String {
        return try {
            val ops = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ops.unsafeCheckOpNoThrow(
                    AppOpsManager.OPSTR_RECORD_AUDIO,
                    Process.myUid(),
                    packageName
                )
            } else {
                @Suppress("DEPRECATION")
                ops.checkOpNoThrow(
                    AppOpsManager.OPSTR_RECORD_AUDIO,
                    Process.myUid(),
                    packageName
                )
            }
            when (mode) {
                AppOpsManager.MODE_ALLOWED -> "allowed"
                AppOpsManager.MODE_IGNORED -> "ignored (the system is muting this app)"
                AppOpsManager.MODE_ERRORED -> "errored"
                AppOpsManager.MODE_DEFAULT -> "default"
                else -> "unknown ($mode)"
            }
        } catch (e: Exception) {
            "unavailable (${e.message})"
        }
    }

    /**
     * Every input the system will offer, named.
     *
     * A `bluetoothSco` entry here is the single most useful line in the whole
     * report: it means an accessory microphone exists, and an audio plugin
     * left to its own devices will route the capture to it.
     */
    private fun inputDevices(audio: AudioManager): List<String> {
        return try {
            audio.getDevices(AudioManager.GET_DEVICES_INPUTS).map { device ->
                "${typeName(device.type)} · ${device.productName}"
            }
        } catch (e: Exception) {
            listOf("unavailable (${e.message})")
        }
    }

    private fun typeName(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "builtinMic"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetoothSco"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "bluetoothA2dp"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wiredHeadset"
        AudioDeviceInfo.TYPE_USB_DEVICE -> "usbDevice"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "usbHeadset"
        AudioDeviceInfo.TYPE_TELEPHONY -> "telephony"
        AudioDeviceInfo.TYPE_FM_TUNER -> "fmTuner"
        else -> "type$type"
    }

    /**
     * Opens `AudioRecord` exactly as the app asks the plugin to, and listens.
     *
     * Non-blocking reads, deliberately. A blocking read is the call the whole
     * recording bug hides behind: on a microphone that delivers nothing it
     * never returns, and a diagnostic that hangs on the failure it is meant
     * to diagnose is worse than none. This one always finishes.
     */
    @SuppressLint("MissingPermission")
    private fun capture(): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()

        val minBuffer = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuffer <= 0) {
            out["capture"] = "getMinBufferSize failed ($minBuffer)"
            return out
        }

        val bufferBytes = minBuffer * 2
        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufferBytes
            )
        } catch (e: Exception) {
            out["capture"] = "could not construct AudioRecord: ${e.message}"
            return out
        }

        try {
            val initialised = recorder.state == AudioRecord.STATE_INITIALIZED
            out["recorderState"] =
                if (initialised) "initialized" else "uninitialized(${recorder.state})"
            if (!initialised) {
                out["capture"] = "AudioRecord would not initialise"
                return out
            }

            recorder.startRecording()
            // The silent failure at the heart of the bug: `startRecording()`
            // throws nothing when the audio policy layer refuses it, and the
            // only evidence is this field still reading "stopped".
            out["recordingState"] =
                if (recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                    "recording"
                } else {
                    "stopped(${recorder.recordingState}) — the HAL refused the start"
                }

            val buffer = ShortArray(bufferBytes / 2)
            var totalBytes = 0L
            var peak = 0
            var readError = 0
            val deadline = SystemClock.elapsedRealtime() + LISTEN_MS

            while (SystemClock.elapsedRealtime() < deadline) {
                // Non-blocking, which needs API 23 — the app's minimum is 24.
                val read = recorder.read(
                    buffer,
                    0,
                    buffer.size,
                    AudioRecord.READ_NON_BLOCKING
                )
                if (read < 0) {
                    readError = read
                    break
                }
                if (read == 0) {
                    Thread.sleep(20)
                    continue
                }
                totalBytes += read * 2
                for (i in 0 until read) {
                    val magnitude = abs(buffer[i].toInt())
                    if (magnitude > peak) peak = magnitude
                }
            }

            out["listenedMs"] = LISTEN_MS
            out["bytesCaptured"] = totalBytes
            out["peakSample"] = peak
            if (readError != 0) out["readError"] = readError
            // The verdict, in one line, because it is the line that gets
            // pasted into a bug report.
            out["verdict"] = when {
                readError != 0 -> "read() failed with $readError"
                totalBytes == 0L -> "no audio at all — the microphone delivered nothing"
                peak == 0 -> "digital silence — frames arrived, every sample was zero"
                else -> "working — captured $totalBytes bytes, peak $peak of 32767"
            }
        } finally {
            try {
                if (recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                    recorder.stop()
                }
            } catch (_: Exception) {
                // Nothing useful follows. The release below is what matters.
            }
            recorder.release()
        }

        return out
    }
}
