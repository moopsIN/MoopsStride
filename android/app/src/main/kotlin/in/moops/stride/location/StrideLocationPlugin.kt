package `in`.moops.stride.location

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource

class StrideLocationPlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var speechChannel: MethodChannel
    private var speech: StrideSpeech? = null
    private var context: Context? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        
        methodChannel = MethodChannel(flutterPluginBinding.binaryMessenger, "stride/location/methods")
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(flutterPluginBinding.binaryMessenger, "stride/location/events")
        eventChannel.setStreamHandler(this)

        val strideSpeech = StrideSpeech(flutterPluginBinding.applicationContext)
        speech = strideSpeech
        speechChannel = MethodChannel(flutterPluginBinding.binaryMessenger, "stride/speech")
        speechChannel.setMethodCallHandler(strideSpeech)
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "start" -> {
                val intent = Intent(context, StrideLocationService::class.java)
                try {
                    ContextCompat.startForegroundService(context!!, intent)
                    result.success(true)
                } catch (e: Exception) {
                    // e.g. ForegroundServiceStartNotAllowedException if the
                    // app isn't in the foreground (Android 12+).
                    result.error("START_FAILED", e.message, null)
                }
            }
            "stop" -> {
                val intent = Intent(context, StrideLocationService::class.java)
                context?.stopService(intent)
                result.success(true)
            }
            "updateNotification" -> {
                // Live stats, formatted and localized in Dart. Ignored if the
                // service isn't running (e.g. a late update after stop).
                val args = call.arguments as? Map<*, *>
                StrideLocationService.instance?.updateNotification(
                    args?.get("title") as? String,
                    args?.get("text") as? String,
                    (args?.get("elapsedMs") as? Number)?.toLong(),
                    args?.get("running") == true,
                )
                result.success(true)
            }
            "isIgnoringBatteryOptimizations" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    val pm = context?.getSystemService(Context.POWER_SERVICE) as PowerManager
                    val isIgnoring = pm.isIgnoringBatteryOptimizations(context?.packageName)
                    result.success(isIgnoring)
                } else {
                    result.success(true)
                }
            }
            "requestIgnoreBatteryOptimizations" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                    intent.data = Uri.parse("package:${context?.packageName}")
                    intent.flags = Intent.FLAG_ACTIVITY_NEW_TASK
                    context?.startActivity(intent)
                    result.success(true)
                } else {
                    result.success(true)
                }
            }
            "getCurrentPosition" -> {
                try {
                    val fusedLocationClient = LocationServices.getFusedLocationProviderClient(context!!)
                    fusedLocationClient.getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, CancellationTokenSource().token)
                        .addOnSuccessListener { location ->
                            if (location != null) {
                                val locationMap = mapOf(
                                    "latitude" to location.latitude,
                                    "longitude" to location.longitude,
                                    "accuracy" to location.accuracy.toDouble(),
                                    "altitude" to (if (location.hasAltitude()) location.altitude else null),
                                    "hasAltitude" to location.hasAltitude(),
                                    "timestamp" to location.time
                                )
                                result.success(locationMap)
                            } else {
                                result.success(null)
                            }
                        }
                        .addOnFailureListener {
                            result.success(null)
                        }
                } catch (e: SecurityException) {
                    result.success(null)
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        StrideLocationService.eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        StrideLocationService.eventSink = null
    }

    /**
     * The Flutter engine (where the run is recorded) is going away: stop
     * tracking with it, so GPS, the foreground service and its notification
     * don't outlive the app. The run itself is checkpointed and comes back
     * on next launch.
     */
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        StrideLocationService.eventSink = null
        context?.let { it.stopService(Intent(it, StrideLocationService::class.java)) }
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        speechChannel.setMethodCallHandler(null)
        speech?.shutdown()
        speech = null
        context = null
    }
}
