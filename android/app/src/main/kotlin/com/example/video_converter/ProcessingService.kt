package com.example.video_converter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Keeps the existing process/engine alive; never reconstructs or starts jobs. */
class ProcessingService : Service() {
    companion object {
        const val START = "video_converter.processing.start"
        const val CANCEL = "video_converter.processing.cancel."
        internal const val CHANNEL = "media_processing"
        private const val NOTIFICATION = 4101
    }
    private var token: String? = null
    private var wake: PowerManager.WakeLock? = null
    private var finishing = false
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val id = intent?.getStringExtra("token")
        if (id == null || id != ProcessingHost.token) { if (token == null) stopSelf(); return START_NOT_STICKY }
        if (intent.action == CANCEL + id) { ProcessingHost.stop(id, "canceled"); return START_NOT_STICKY }
        if (intent.action != START) return START_NOT_STICKY
        token = id; finishing = false
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Media processing", NotificationManager.IMPORTANCE_LOW))
        try {
            val type = if (Build.VERSION.SDK_INT >= 35) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
                else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            startForeground(NOTIFICATION, notification(0, "planning"), type)
            wake = (getSystemService(POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "video_converter:processing").also {
                    it.setReferenceCounted(false); it.acquire(6 * 60 * 60 * 1000L)
                }
            ProcessingHost.service = this
            ProcessingHost.ready(id)
        } catch (_: Exception) { ProcessingHost.failed(id); release() }
        return START_NOT_STICKY
    }
    private fun notification(percent: Int, stage: String): Notification {
        val id = token ?: "inactive"
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        // The action is unique per lease. A retained old PendingIntent cannot
        // receive updated extras and cancel a later conversion.
        val cancel = PendingIntent.getService(this, 0, Intent(this, ProcessingService::class.java)
            .setAction(CANCEL + id).putExtra("token", id), PendingIntent.FLAG_IMMUTABLE)
        val text = when (stage) {
            "inspecting" -> "Inspecting media"
            "correction" -> "Adjusting size: final attempt"
            "validating" -> "Validating result"
            "processing" -> "Converting media"
            else -> "Preparing conversion"
        }
        return Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_processing)
            .setContentTitle(applicationInfo.loadLabel(packageManager)).setContentText(text)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setCategory(Notification.CATEGORY_PROGRESS)
            .setProgress(100, percent, percent == 0)
            .addAction(Notification.Action.Builder(null, "Cancel", cancel).build()).build()
    }
    fun update(percent: Int, stage: String) {
        if (!finishing) getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification(percent, stage))
    }
    fun release() {
        if (finishing) return
        finishing = true
        if (wake?.isHeld == true) wake?.release()
        wake = null
        stopForeground(STOP_FOREGROUND_REMOVE); stopSelf()
    }
    override fun onTimeout(startId: Int, fgsType: Int) {
        token?.let { ProcessingHost.stop(it, "interrupted") }
        release() // Meet the OS deadline without waiting for Dart or I/O.
    }
    override fun onDestroy() {
        if (!finishing) token?.let { ProcessingHost.stop(it, "interrupted") }
        if (ProcessingHost.service === this) ProcessingHost.service = null
        release(); super.onDestroy()
    }
}
