package `in`.moops.stride

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import `in`.moops.stride.location.StrideLocationPlugin

class MainActivity : FlutterActivity() {
    private var gpxChannel: MethodChannel? = null
    private var pendingPick: MethodChannel.Result? = null

    companion object {
        private const val PICK_GPX = 4711

        /** Read at most one byte past the import limit, so Dart can say "too large". */
        private const val MAX_GPX_BYTES = 10 * 1024 * 1024
    }

    /** A file left by [GpxReceiverActivity]: tell Dart, which takes it. */
    override fun onResume() {
        super.onResume()
        if (GpxReceiverActivity.incomingFile(this).exists() || GpxReceiverActivity.failedMarker(this).exists()) {
            gpxChannel?.invokeMethod("incoming", null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(StrideLocationPlugin())

        // Back during a run sends the app to the background (like Home)
        // instead of finishing the activity and ending the run.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "stride/app")
            .setMethodCallHandler { call, result ->
                if (call.method == "moveToBack") {
                    result.success(moveTaskToBack(true))
                } else {
                    result.notImplemented()
                }
            }

        // GPX import: the system document picker (no storage permission),
        // and files opened or shared from other apps.
        gpxChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "stride/gpx").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> pickGpx(result)
                    "takeIncoming" -> takeIncoming(result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        gpxChannel?.setMethodCallHandler(null)
        gpxChannel = null
        pendingPick?.success(null)
        pendingPick = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /** Hands over (and deletes) the file [GpxReceiverActivity] left, if any. */
    private fun takeIncoming(result: MethodChannel.Result) {
        val failed = GpxReceiverActivity.failedMarker(this)
        if (failed.exists()) {
            failed.delete()
            result.error("COPY_FAILED", "The shared file couldn't be read", null)
            return
        }
        val file = GpxReceiverActivity.incomingFile(this)
        val main = Handler(Looper.getMainLooper())
        Thread {
            val bytes = try {
                if (file.exists()) file.readBytes() else null
            } catch (e: Exception) {
                Log.w("MainActivity", "Could not read incoming GPX file", e)
                null
            } finally {
                file.delete()
            }
            main.post { result.success(bytes) }
        }.start()
    }

    private fun pickGpx(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("BUSY", "A file is already being picked", null)
            return
        }
        // Any file: many apps label .gpx as a generic type. The importer
        // rejects anything that isn't GPX with a clear message.
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            pendingPick = result
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK_GPX)
        } catch (e: Exception) {
            pendingPick = null
            result.error("NO_PICKER", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_GPX) return
        val result = pendingPick ?: return
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
        } else {
            readInBackground(uri, result)
        }
    }

    /** Reads up to [MAX_GPX_BYTES] + 1 bytes off the main thread. */
    private fun readInBackground(uri: Uri, result: MethodChannel.Result) {
        val main = Handler(Looper.getMainLooper())
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { input ->
                    val buffer = java.io.ByteArrayOutputStream()
                    val chunk = ByteArray(64 * 1024)
                    var total = 0
                    while (total <= MAX_GPX_BYTES) {
                        val n = input.read(chunk)
                        if (n < 0) break
                        buffer.write(chunk, 0, n)
                        total += n
                    }
                    buffer.toByteArray()
                }
                main.post { result.success(bytes) }
            } catch (e: Exception) {
                Log.w("MainActivity", "Could not read GPX file", e)
                main.post { result.error("READ_FAILED", e.message, null) }
            }
        }.start()
    }
}
