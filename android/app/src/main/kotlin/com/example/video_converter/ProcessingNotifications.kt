package com.example.video_converter

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Optional, explicitly requested UI permission; never admits or starts media. */
internal object ProcessingNotifications {
    private const val REQUEST = 4707
    private var owner = WeakReference<Activity>(null)
    private var pending: MethodChannel.Result? = null
    val hasPending: Boolean get() = pending != null

    fun status(context: Context): String {
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            // This does not claim that Android will display another prompt.
            // Settings remains available even after a permanent denial.
            return "permissionRequired"
        }
        val manager = context.getSystemService(NotificationManager::class.java)
        val channel = manager.getNotificationChannel(ProcessingService.CHANNEL)
        return if (manager.areNotificationsEnabled() && channel?.importance != NotificationManager.IMPORTANCE_NONE) "enabled" else "disabled"
    }

    fun request(host: Activity, result: MethodChannel.Result) {
        check(!host.isFinishing && pending == null)
        if (Build.VERSION.SDK_INT < 33 || status(host) != "permissionRequired") {
            result.success(status(host)); return
        }
        owner = WeakReference(host); pending = result
        try {
            host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST)
        } catch (_: Exception) {
            detach(host)
        }
    }

    fun permissionResult(host: Activity, code: Int): Boolean {
        if (code != REQUEST) return false
        if (owner.get() === host) {
            val reply = pending; pending = null; owner.clear()
            reply?.success(status(host))
        }
        return true
    }

    fun settings(host: Activity) {
        check(!host.isFinishing)
        host.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, host.packageName))
    }

    fun detach(host: Activity) {
        if (owner.get() !== host) return
        val reply = pending; pending = null; owner.clear()
        reply?.error("notificationUnavailable", "Notification settings could not be updated.", null)
    }
}
