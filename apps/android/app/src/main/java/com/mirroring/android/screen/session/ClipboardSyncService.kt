package com.mirroring.android.screen.session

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
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.mirroring.android.AppVariant
import com.mirroring.android.MainActivity
import com.mirroring.android.R

/// Keeps the clipboard sync TLS connection alive while either clipboard switch
/// is on. Foreground service type connectedDevice with a Stop action.
class ClipboardSyncService : Service() {
    private lateinit var notificationManager: NotificationManager

    override fun onCreate() {
        super.onCreate()
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        Log.d(TAG, "onStartCommand action=$action")
        when (action) {
            ACTION_STOP -> {
                stopClipboardSync()
                return START_NOT_STICKY
            }
            else -> {
                if (!isClipboardSyncEnabled(this)) {
                    Log.i(TAG, "clipboard sync disabled — stopping service")
                    stopForegroundRemove()
                    stopSelf()
                    return START_NOT_STICKY
                }
                try {
                    ServiceCompat.startForeground(
                        this,
                        NOTIFICATION_ID,
                        buildNotification(),
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                    )
                } catch (e: SecurityException) {
                    Log.w(TAG, "startForeground failed: ${e.javaClass.simpleName}")
                    stopSelf()
                    return START_NOT_STICKY
                }
                ClipboardSender.get(applicationContext).start()
            }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        ClipboardSender.get(applicationContext).stop()
        super.onDestroy()
    }

    private fun stopClipboardSync() {
        getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(ClipboardSender.KEY_SEND_ENABLED, false)
            .putBoolean(ClipboardSender.KEY_RECEIVE_ENABLED, false)
            .apply()
        ClipboardSender.get(applicationContext).stop()
        stopForegroundRemove()
        stopSelf()
    }

    private fun stopForegroundRemove() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                getString(R.string.channel_name_clipboard),
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = getString(R.string.channel_description_clipboard)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PRIVATE
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stopIntent = Intent(this, ClipboardSyncService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(getString(R.string.notification_clipboard_title))
            .setContentText(getString(R.string.notification_clipboard_text))
            .setContentIntent(openPending)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .addAction(
                NotificationCompat.Action.Builder(
                    R.drawable.ic_launcher_foreground,
                    getString(R.string.notification_stop_action),
                    stopPending,
                ).build()
            )
            .build()
    }

    companion object {
        private const val TAG = "ClipboardSyncService"
        private val PREFS = AppVariant.prefsMain
        private const val CHANNEL_ID = "mirroring_clipboard"
        const val NOTIFICATION_ID = 1002
        const val ACTION_START = "com.mirroring.android.action.START_CLIPBOARD_SYNC"
        const val ACTION_STOP = "com.mirroring.android.action.STOP_CLIPBOARD_SYNC"

        fun isClipboardSyncEnabled(context: Context): Boolean {
            val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            return prefs.getBoolean(ClipboardSender.KEY_SEND_ENABLED, false) ||
                prefs.getBoolean(ClipboardSender.KEY_RECEIVE_ENABLED, false)
        }

        /// Call after either clipboard preference changes. Starts or stops the
        /// foreground service so it runs only while a clipboard switch is on.
        fun onPreferencesChanged(context: Context) {
            val app = context.applicationContext
            if (isClipboardSyncEnabled(app)) {
                ensureRunningIfEnabled(app)
            } else {
                app.stopService(Intent(app, ClipboardSyncService::class.java))
                ClipboardSender.get(app).stop()
            }
        }

        /// Starts the foreground service if a clipboard switch is on. Call from
        /// a foreground UI context (startup, pairing, toggles).
        fun ensureRunningIfEnabled(context: Context) {
            val app = context.applicationContext
            if (!isClipboardSyncEnabled(app)) return
            try {
                ContextCompat.startForegroundService(
                    app,
                    Intent(app, ClipboardSyncService::class.java).apply { action = ACTION_START },
                )
            } catch (e: Exception) {
                Log.w(TAG, "Could not start clipboard sync service: ${e.javaClass.simpleName}")
            }
        }
    }
}
