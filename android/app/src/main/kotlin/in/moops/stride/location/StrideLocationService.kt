package `in`.moops.stride.location

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import `in`.moops.stride.MainActivity
import `in`.moops.stride.R

class StrideLocationService : Service() {
    private val CHANNEL_ID = "stride_location_channel"
    private val NOTIFICATION_ID = 1001

    private lateinit var fusedLocationClient: FusedLocationProviderClient
    private var locationCallback: LocationCallback? = null
    private var notificationBuilder: NotificationCompat.Builder? = null

    /** Set once the service is going away: no notification may be posted after. */
    private var stopping = false

    // This lets StrideLocationPlugin pass the EventSink reference, and reach
    // the running service to update its notification.
    companion object {
        var eventSink: io.flutter.plugin.common.EventChannel.EventSink? = null
        var instance: StrideLocationService? = null
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        fusedLocationClient = LocationServices.getFusedLocationProviderClient(this)
    }

    /**
     * Shows live stats in the ongoing notification. Built to be cheap:
     * while [running], the elapsed time is a system chronometer that ticks
     * on its own (the app never updates it), so [text] only carries
     * distance and speed and changes rarely. Paused, the chronometer stops
     * and [text] holds the frozen time. Quiet: low-importance channel,
     * alerts only once. Null text restores the default wording.
     */
    fun updateNotification(title: String?, text: String?, elapsedMs: Long?, running: Boolean) {
        if (stopping) return
        val builder = notificationBuilder ?: return
        // The title comes from Dart in the app's language, which may not be
        // the phone's; the resource is the fallback.
        builder.setContentTitle(title ?: getString(R.string.tracking_notification_title))
        builder.setContentText(text ?: getString(R.string.tracking_notification_text))
        if (running && elapsedMs != null) {
            builder.setWhen(System.currentTimeMillis() - elapsedMs)
                .setUsesChronometer(true)
                .setShowWhen(true)
        } else {
            builder.setUsesChronometer(false).setShowWhen(false)
        }
        try {
            NotificationManagerCompat.from(this).notify(NOTIFICATION_ID, builder.build())
        } catch (e: SecurityException) {
            // Notifications turned off: the run carries on without live stats.
            Log.w("StrideLocationService", "Could not update notification", e)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createNotificationChannel()

        val notificationIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            notificationIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(getString(R.string.tracking_notification_title))
            .setContentText(getString(R.string.tracking_notification_text))
            .setSmallIcon(R.drawable.ic_stat_stride)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            // Shown in full on the lock screen: it holds only distance and
            // speed (or "Paused"), never a location.
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Notification.CATEGORY_WORKOUT
                else NotificationCompat.CATEGORY_PROGRESS
            )
        notificationBuilder = builder
        val notification: Notification = builder.build()

        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
            )
        } catch (e: Exception) {
            // Location permission missing, or started while not allowed
            // (Android 12+ background start restrictions).
            Log.e("StrideLocationService", "Could not start foreground service", e)
            android.os.Handler(Looper.getMainLooper()).post {
                eventSink?.error("START_FAILED", "Could not start location tracking", null)
            }
            stopSelf()
            return START_NOT_STICKY
        }
        startLocationUpdates()

        // Not sticky: fixes are processed in Dart, so a service restarted by
        // the system without the app would track for nobody. The unfinished
        // run is checkpointed by the app and restored on next launch.
        return START_NOT_STICKY
    }

    /// Swiping the app away ends the Flutter engine that records the run;
    /// stop tracking too instead of leaving an orphaned GPS notification.
    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        stopping = true
        stopSelf()
    }

    private fun startLocationUpdates() {
        locationCallback?.let {
            fusedLocationClient.removeLocationUpdates(it)
        }

        // Tuned for walking & running. High accuracy is needed for a usable
        // route, but a ~2s desired interval (allowing down to 1s when the
        // user is moving fast) plus a 5m displacement filter stops the GPS
        // from waking every second for sub-5m jitter while standing still —
        // that jitter was the source of phantom distance and erratic pace,
        // and constant 1Hz high-accuracy fixes are the main battery drain.
        val locationRequest = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 2000L)
            .setMinUpdateIntervalMillis(1000L)
            .setMinUpdateDistanceMeters(5f)
            .build()

        locationCallback = object : LocationCallback() {
            override fun onLocationResult(locationResult: LocationResult) {
                for (location in locationResult.locations) {
                    val locationMap = mapOf(
                        "latitude" to location.latitude,
                        "longitude" to location.longitude,
                        "accuracy" to location.accuracy.toDouble(),
                        "altitude" to (if (location.hasAltitude()) location.altitude else null),
                        "hasAltitude" to location.hasAltitude(),
                        "timestamp" to location.time
                    )
                    
                    // Fire onto the main thread for EventSink
                    android.os.Handler(Looper.getMainLooper()).post {
                        eventSink?.success(locationMap)
                    }
                }
            }
        }

        try {
            fusedLocationClient.requestLocationUpdates(
                locationRequest,
                locationCallback!!,
                Looper.getMainLooper()
            )
        } catch (e: SecurityException) {
            Log.e("StrideLocationService", "Missing location permissions", e)
            android.os.Handler(Looper.getMainLooper()).post {
                eventSink?.error("PERMISSION_DENIED", "Location permission was revoked", null)
            }
            stopSelf()
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val serviceChannel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.tracking_channel_name),
                NotificationManager.IMPORTANCE_LOW
            )
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(serviceChannel)
        }
    }

    override fun onDestroy() {
        stopping = true
        super.onDestroy()
        if (instance === this) instance = null
        notificationBuilder = null
        eventSink = null
        locationCallback?.let {
            fusedLocationClient.removeLocationUpdates(it)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            stopForeground(true)
        }
        // Belt and braces: an update posted with notify() is a plain
        // notification, which stopForeground alone wouldn't remove.
        NotificationManagerCompat.from(this).cancel(NOTIFICATION_ID)
    }

    override fun onBind(intent: Intent?): IBinder? {
        return null
    }
}
