package `in`.moops.stride

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.util.Log
import java.io.File

/**
 * Receives GPX files opened or shared from other apps. It never shows
 * anything: it copies the file into the app's private storage and brings
 * the app forward (like its launcher icon would), where MainActivity hands
 * the file to Dart. Keeping this out of MainActivity means another app can
 * never start a second copy of Stride in its own task, which could end a
 * run in progress when it closed.
 */
class GpxReceiverActivity : Activity() {
    companion object {
        /** One file waits at a time; a newer one replaces it. */
        fun incomingFile(activity: Activity) = File(activity.filesDir, "incoming.gpx")

        /** Left when a file couldn't be copied, so the app can say so. */
        fun failedMarker(activity: Activity) = File(activity.filesDir, "incoming.gpx.failed")

        /** One byte past the import limit is enough to report "too large". */
        const val MAX_BYTES = 10 * 1024 * 1024 + 1
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uri: Uri? = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            }
            else -> null
        }
        if (uri == null) {
            finish()
            return
        }
        // Copy off the main thread (files can be up to 10 MB), then open the app.
        Thread {
            var copied = false
            try {
                contentResolver.openInputStream(uri)?.use { input ->
                    val target = incomingFile(this)
                    val tmp = File(target.path + ".tmp")
                    tmp.outputStream().use { out ->
                        val chunk = ByteArray(64 * 1024)
                        var total = 0
                        while (total < MAX_BYTES) {
                            val n = input.read(chunk, 0, minOf(chunk.size, MAX_BYTES - total))
                            if (n < 0) break
                            out.write(chunk, 0, n)
                            total += n
                        }
                    }
                    copied = tmp.renameTo(target)
                }
            } catch (e: Exception) {
                Log.w("GpxReceiverActivity", "Could not copy GPX file", e)
            }
            try {
                if (copied) failedMarker(this).delete() else failedMarker(this).createNewFile()
            } catch (_: Exception) {}
            runOnUiThread {
                packageManager.getLaunchIntentForPackage(packageName)?.let {
                    it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(it)
                }
                finish()
            }
        }.start()
    }
}
