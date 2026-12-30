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

    /** A notification button. With the app lock on it opens the app, which asks first. */
    private fun button(context: Context, routerId: String, mac: String, act: String, code: Int): PendingIntent = if (AppLock.on(context)) PendingIntent.getActivity(
        context, code,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra("act", act).putExtra("mac", mac).putExtra("router", routerId),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    ) else PendingIntent.getBroadcast(
        context, code,
        Intent(context, ActionReceiver::class.java).putExtra("act", act).putExtra("mac", mac).putExtra("router", routerId),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    /** What a notification button does, and what to say afterwards. */
    suspend fun run(context: Context, routerId: String, act: String, mac: String): String {
        val api = Api(context, routerId)
        val said = when (act) {
            "approve" -> { api.approve(mac); "Device approved" }
            "only" -> { api.post("approve", org.json.JSONObject().put("mac", mac).put("only", true)); "Internet only" }
            "block" -> { api.block(mac); "Device blocked" }
            "more_yes", "more_no" -> {
                api.post("ask_answer", org.json.JSONObject().put("mac", mac).put("ok", act == "more_yes"))
                if (act == "more_yes") "Allowed" else "Refused"
            }
            else -> throw IllegalStateException("unknown button")
        }
        cancel(context, routerId, if (act.startsWith("more_")) "more/$mac" else mac)
        return said
    }

    /** A child asks for more time, with Allow / No. */
    fun moreTime(context: Context, routerId: String, title: String, text: String, mac: String, buttons: Boolean) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) return
        val id = notifId(routerId, "more/$mac")
        val n = NotificationCompat.Builder(context, CH_DEVICES)
            .setSmallIcon(R.drawable.ic_shield)
            .setContentTitle(title).setContentText(text)
            .setContentIntent(openApp(context))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setTimeoutAfter(3_600_000)
            .apply { if (buttons) {
                addAction(0, "Allow", button(context, routerId, mac, "more_yes", id * 4 + 1))
                addAction(0, "No", button(context, routerId, mac, "more_no", id * 4 + 2))
            } }
            .build()
        NotificationManagerCompat.from(context).notify(id, n)
    }

    /** "New device wants to join" with Approve / Block buttons. [old]: what it probably was before it changed its MAC. */
    fun newDevice(context: Context, routerId: String, prefix: String, d: Device, buttons: Boolean, old: Device? = null) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) return
        val id = notifId(routerId, d.mac)
        fun action(act: String, code: Int) = button(context, routerId, d.mac, act, id * 4 + code)
        val detail = listOf(d.ip, d.mac).filter { it.isNotEmpty() }.joinToString(" · ")
        val n = NotificationCompat.Builder(context, CH_DEVICES)
            .setSmallIcon(R.drawable.ic_shield)
            .setContentTitle("${prefix}New device: ${d.label}")
            .setContentText("Wants to join your network · $detail")
            .setStyle(NotificationCompat.BigTextStyle().bigText(
                "${d.label} wants to join your network.\n$detail\nIt has no internet until you approve it." +
                    (old?.let { "\nIt may be ${it.label} with a new MAC address: open Doorman to keep its settings." } ?: "")))
            .setContentIntent(openApp(context))
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .apply { if (buttons) {
                addAction(0, "Approve", action("approve", 1))
                if (d.only != null) addAction(0, "Internet only", action("only", 3))
                addAction(0, "Block", action("block", 2))
            } }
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
