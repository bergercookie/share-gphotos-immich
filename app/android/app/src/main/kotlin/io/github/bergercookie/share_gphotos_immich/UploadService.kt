package io.github.bergercookie.share_gphotos_immich

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the app alive while photos upload, so the owner can switch to another
 * app. The uploads themselves run in Dart, see lib/data/engine.dart.
 */
class UploadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val type =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        ServiceCompat.startForeground(this, ID, notification(this, intent?.getIntExtra(PHOTOS, 1) ?: 1), type)
        running = true
        if (stopSoon) stopSelf()
        return START_NOT_STICKY
    }

    /** Android allows six hours a day. The rest continues when the app is open. */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onTaskRemoved(rootIntent: Intent?) = stopSelf()

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    companion object {
        private const val ID = 1
        private const val CHANNEL = "uploads"
        private const val PHOTOS = "photos"
        private var running = false

        // A service that was asked to start must first show itself, even when
        // the work is over by then.
        private var stopSoon = false

        /** Shows how many photos are left, or stops when there are none. */
        fun show(context: Context, photos: Int) {
            stopSoon = photos == 0
            val intent = Intent(context, UploadService::class.java).putExtra(PHOTOS, photos)
            when {
                photos == 0 -> if (running) context.stopService(intent)
                running ->
                    context.getSystemService(NotificationManager::class.java).notify(ID, notification(context, photos))
                else ->
                    try {
                        ContextCompat.startForegroundService(context, intent)
                    } catch (_: IllegalStateException) {
                        // Android forbids this from the background. The photos
                        // stay queued and continue when the app is opened.
                    }
            }
        }

        private fun notification(context: Context, photos: Int): Notification {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel(CHANNEL, context.getString(R.string.uploads), NotificationManager.IMPORTANCE_LOW),
                )
            }
            val open =
                PendingIntent.getActivity(
                    context,
                    0,
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE,
                )
            return NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_launcher_monochrome)
                .setContentTitle(context.resources.getQuantityString(R.plurals.uploading, photos, photos))
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }
    }
}
