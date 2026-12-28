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
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager
import android.widget.Toast
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.mirroring.android.R
import com.mirroring.android.domain.CertificateStore
import com.mirroring.android.screen.session.ShareErrorKind
import com.mirroring.android.screen.session.ShareSession
import com.mirroring.android.screen.session.ShareSessionStatus
import com.mirroring.android.ui.state.DebugStats

class ShareService : Service() {

    private lateinit var notificationManager: NotificationManager
    private var sessionGeneration = 0L
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onCreate() {
        super.onCreate()
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        Log.d(TAG, "onStartCommand action=$action startId=$startId")
        when (action) {
            ACTION_START -> {
                val resultData = intent?.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
                Log.d(TAG, "onStartCommand ACTION_START: resultCode=$resultCode hasResultData=${resultData != null}")

                // Invalid or missing consent: never start sharing.
                if (!consentValid(resultCode, resultData != null)) {
                    Log.e(TAG, "consentValid=false — stopping service")
                    stopSelf()
                    return START_NOT_STICKY
                }
                val data = resultData ?: return START_NOT_STICKY

                val pinnedFingerprintSha256 = intent.getStringExtra(EXTRA_PINNED_FINGERPRINT) ?: return START_NOT_STICKY
                val host = intent.getStringExtra(EXTRA_HOST) ?: return START_NOT_STICKY
                val mediaHost = intent.getStringExtra(EXTRA_MEDIA_HOST) ?: host
                val port = intent.getIntExtra(EXTRA_PORT, 0)
                val macDeviceId = intent.getStringExtra(EXTRA_MAC_DEVICE_ID) ?: return START_NOT_STICKY
                val myDeviceId = intent.getStringExtra(EXTRA_MY_DEVICE_ID) ?: return START_NOT_STICKY
                val myDeviceName = intent.getStringExtra(EXTRA_MY_DEVICE_NAME) ?: return START_NOT_STICKY
                val audioEnabled = intent.getBooleanExtra(EXTRA_AUDIO_ENABLED, false)

                // Start foreground FIRST with the mediaProjection type before any capture work (Android 14+).
                try {
                    ServiceCompat.startForeground(
                        this,
                        SHARE_NOTIFICATION_ID,
                        buildSharingNotification(),
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
                    )
                } catch (e: SecurityException) {
                    Toast.makeText(this, R.string.mirroring_sharing_error_title, Toast.LENGTH_LONG).show()
                    stopSelf()
                    return START_NOT_STICKY
                }

                // Acquire Wi-Fi low-latency lock while sharing (keeps Wi-Fi active
                // even if the screen is off or another app is in the foreground).
                try {
                    val wm = getSystemService(Context.WIFI_SERVICE) as WifiManager
                    wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "mirroring_share")
                    wifiLock?.setReferenceCounted(false)
                    wifiLock?.acquire()
                    Log.i(TAG, "Wi-Fi lock acquired: ${wifiLock?.isHeld}")
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to acquire Wi-Fi lock: ${e.javaClass.simpleName}", e)
                }

                val generation = ++sessionGeneration
                ShareSessionStatus.clear()
                Log.d(TAG, "onStartCommand ACTION_START: host=$host mediaHost=$mediaHost port=$port resultCode=$resultCode")
                ShareSession.start(
                    context = this,
                    resultCode = resultCode,
                    resultData = data,
                    pinnedFingerprintSha256 = pinnedFingerprintSha256,
                    keyManagers = CertificateStore.keyManagers(),
                    host = host,
                    mediaHost = mediaHost,
                    port = port,
                    macDeviceId = macDeviceId,
                    myDeviceId = myDeviceId,
                    myDeviceName = myDeviceName,
                    audioEnabled = audioEnabled,
                    onStopped = {

                        if (generation == sessionGeneration) {
                            releaseWifiLock()
                            stopForeground(true)
                            stopSelf()
                        }
                    },
                    onStats = onStats,
                    onError = { kind: ShareErrorKind, detail: String? ->
                        ShareSessionStatus.fail(kind, detail)
                    },
                )
            }
            ACTION_STOP -> {
                sessionGeneration++
                ShareSessionStatus.clear()
                releaseWifiLock()
                ShareSession.stop()
                stopForeground(true)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        sessionGeneration++
        releaseWifiLock()
        ShareSession.stop()
        super.onDestroy()
    }

    private fun releaseWifiLock() {
        wifiLock?.let {
            if (it.isHeld) it.release()
        }
        wifiLock = null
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
            .setContentIntent(stopPending)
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
        private const val TAG = "ShareService"
        private const val CHANNEL_ID = "mirroring_sharing"
        private const val SHARE_NOTIFICATION_ID = 1001

        /** Callback for raw media stats updates (FPS, bitrate, RTT) from ShareSession. */
        var onStats: ((DebugStats) -> Unit)? = null

        /** True only when the user approved screen capture (RESULT_OK) and result data is present. */
        internal fun consentValid(resultCode: Int, hasResultData: Boolean): Boolean =
            resultCode == Activity.RESULT_OK && hasResultData

        const val ACTION_START = "com.mirroring.android.action.START_SHARE"
        const val ACTION_STOP = "com.mirroring.android.action.STOP_SHARE"
        const val EXTRA_RESULT_CODE = "com.mirroring.android.extra.RESULT_CODE"
        const val EXTRA_RESULT_DATA = "com.mirroring.android.extra.RESULT_DATA"
        const val EXTRA_PINNED_FINGERPRINT = "com.mirroring.android.extra.PINNED_FINGERPRINT"
        const val EXTRA_HOST = "com.mirroring.android.extra.HOST"
        const val EXTRA_MEDIA_HOST = "com.mirroring.android.extra.MEDIA_HOST"
        const val EXTRA_PORT = "com.mirroring.android.extra.PORT"
        const val EXTRA_MAC_DEVICE_ID = "com.mirroring.android.extra.MAC_DEVICE_ID"
        const val EXTRA_MY_DEVICE_ID = "com.mirroring.android.extra.MY_DEVICE_ID"
        const val EXTRA_MY_DEVICE_NAME = "com.mirroring.android.extra.MY_DEVICE_NAME"
        const val EXTRA_AUDIO_ENABLED = "com.mirroring.android.extra.AUDIO_ENABLED"
    }
}
