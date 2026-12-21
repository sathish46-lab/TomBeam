package com.mirroring.android.screen

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjectionManager
import android.os.IBinder
import androidx.core.app.NotificationCompat
import com.mirroring.android.R
import com.mirroring.android.screen.session.ShareSession

class ShareService : Service() {

    private lateinit var notificationManager: NotificationManager
    private lateinit var mediaProjectionManager: MediaProjectionManager

    override fun onCreate() {
        super.onCreate()
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        mediaProjectionManager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        when (action) {
            ACTION_START -> {
                val resultData = intent?.getParcelableExtra<Intent>(EXTRA_RESULT_DATA) ?: return START_NOT_STICKY
                val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: return START_NOT_STICKY
                val pinnedFingerprintSha256 = intent.getStringExtra(EXTRA_PINNED_FINGERPRINT) ?: return START_NOT_STICKY
                val host = intent.getStringExtra(EXTRA_HOST) ?: return START_NOT_STICKY
                val port = intent.getIntExtra(EXTRA_PORT, 0)
                val macDeviceId = intent.getStringExtra(EXTRA_MAC_DEVICE_ID) ?: return START_NOT_STICKY
                val myDeviceId = intent.getStringExtra(EXTRA_MY_DEVICE_ID) ?: return START_NOT_STICKY
                val myDeviceName = intent.getStringExtra(EXTRA_MY_DEVICE_NAME) ?: return START_NOT_STICKY

                // Start foreground FIRST before any blocking work (Android 14+ requirement)
                startForeground(SHARE_NOTIFICATION_ID, buildSharingNotification())

                ShareSession.start(
                    context = this,
                    mediaProjectionManager = mediaProjectionManager,
                    resultCode = resultCode,
                    resultData = resultData,
                    pinnedFingerprintSha256 = pinnedFingerprintSha256,
                    keyManagers = emptyArray(),
                    host = host,
                    port = port,
                    macDeviceId = macDeviceId,
                    myDeviceId = myDeviceId,
                    myDeviceName = myDeviceName,
                    onStopped = {
                        stopForeground(true)
                        stopSelf()
                    }
                )
            }
            ACTION_STOP -> {
                ShareSession.stop()
                stopForeground(true)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        ShareSession.stop()
        super.onDestroy()
    }

    private fun createNotificationChannel() {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.channel_name_sharing),
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = getString(R.string.channel_description_sharing)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PRIVATE
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun buildSharingNotification(): Notification {
        val stopIntent = Intent(this, ShareService::class.java).apply { action = ACTION_STOP }
        val stopPending = PendingIntent.getService(
            this, 0, stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(getString(R.string.notification_sharing_title))
            .setContentText(getString(R.string.notification_sharing_text))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(NotificationCompat.Action.Builder(
                R.drawable.ic_launcher_foreground,
                getString(R.string.notification_stop_action),
                stopPending
            ).build())
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "mirroring_sharing"
        private const val SHARE_NOTIFICATION_ID = 1001

        const val ACTION_START = "com.mirroring.android.action.START_SHARE"
        const val ACTION_STOP = "com.mirroring.android.action.STOP_SHARE"
        const val EXTRA_RESULT_CODE = "com.mirroring.android.extra.RESULT_CODE"
        const val EXTRA_RESULT_DATA = "com.mirroring.android.extra.RESULT_DATA"
        const val EXTRA_PINNED_FINGERPRINT = "com.mirroring.android.extra.PINNED_FINGERPRINT"
        const val EXTRA_HOST = "com.mirroring.android.extra.HOST"
        const val EXTRA_PORT = "com.mirroring.android.extra.PORT"
        const val EXTRA_MAC_DEVICE_ID = "com.mirroring.android.extra.MAC_DEVICE_ID"
        const val EXTRA_MY_DEVICE_ID = "com.mirroring.android.extra.MY_DEVICE_ID"
        const val EXTRA_MY_DEVICE_NAME = "com.mirroring.android.extra.MY_DEVICE_NAME"
    }
}
