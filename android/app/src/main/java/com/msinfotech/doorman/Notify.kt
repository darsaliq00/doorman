package com.msinfotech.doorman

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

object Notify {
    const val CH_SERVICE = "service"
    const val CH_DEVICES = "devices"
    const val SERVICE_ID = 1

    fun channels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CH_SERVICE, "Connection to router", NotificationManager.IMPORTANCE_MIN)
                .apply { description = "Shown while Doorman watches for new devices" }
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_DEVICES, "New devices", NotificationManager.IMPORTANCE_HIGH)
                .apply { description = "A new device wants to join your network" }
        )
    }

    fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context, 0, Intent(context, MainActivity::class.java),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    fun service(context: Context, text: String) =
        NotificationCompat.Builder(context, CH_SERVICE)
            .setSmallIcon(R.drawable.ic_shield)
            .setContentTitle("Doorman")
            .setContentText(text)
            .setOngoing(true)
            .setContentIntent(openApp(context))
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .build()

    fun notifId(routerId: String, mac: String) = 1000 + ("$routerId/$mac".hashCode() and 0xffff)

    /** "New device wants to join" with Approve / Block buttons. */
    fun newDevice(context: Context, routerId: String, prefix: String, d: Device) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) return
        val id = notifId(routerId, d.mac)
        // With the app lock on, the buttons open the app, which asks first.
        fun action(act: String, code: Int) = if (AppLock.on(context)) PendingIntent.getActivity(
            context, id * 4 + code,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra("act", act).putExtra("mac", d.mac).putExtra("router", routerId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        ) else PendingIntent.getBroadcast(
            context, id * 4 + code,
            Intent(context, ActionReceiver::class.java).putExtra("act", act).putExtra("mac", d.mac).putExtra("router", routerId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val detail = listOf(d.ip, d.mac).filter { it.isNotEmpty() }.joinToString(" · ")
        val n = NotificationCompat.Builder(context, CH_DEVICES)
            .setSmallIcon(R.drawable.ic_shield)
            .setContentTitle("${prefix}New device: ${d.label}")
            .setContentText("Wants to join your network · $detail")
            .setStyle(NotificationCompat.BigTextStyle().bigText(
                "${d.label} wants to join your network.\n$detail\nIt has no internet until you approve it."))
            .setContentIntent(openApp(context))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .addAction(0, "Approve", action("approve", 1))
            .addAction(0, "Block", action("block", 2))
            .build()
        NotificationManagerCompat.from(context).notify(id, n)
    }

    /** A one-off router event (internet down, ISP loss, …). The key groups
     *  repeats: a newer alert of the same kind replaces the older one. */
    fun event(context: Context, title: String, text: String, key: String = title) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) return
        val n = NotificationCompat.Builder(context, CH_DEVICES)
            .setSmallIcon(R.drawable.ic_shield)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(openApp(context))
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(key.hashCode(), n)
    }

    fun cancel(context: Context, routerId: String, mac: String) =
        NotificationManagerCompat.from(context).cancel(notifId(routerId, mac))
}
