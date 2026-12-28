package com.msinfotech.doorman

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.widget.Toast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Handles the buttons on alerts: Approve / Block, and Allow / No for more time. */
class ActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val mac = intent.getStringExtra("mac") ?: return
        val act = intent.getStringExtra("act") ?: return
        val router = intent.getStringExtra("router") ?: Prefs(context).current?.id ?: return
        // Older alert, posted before the app lock was turned on: open the app instead.
        if (AppLock.on(context)) {
            Toast.makeText(context, "Doorman is locked: open the app to answer", Toast.LENGTH_LONG).show()
            return
        }
        val result = goAsync()
        val app = context.applicationContext
        CoroutineScope(Dispatchers.IO).launch {
            val msg = try {
                Notify.run(app, router, act, mac)
            } catch (e: Exception) {
                "Didn't work: ${e.message?.take(80)}"
            }
            withContext(Dispatchers.Main) { Toast.makeText(app, msg, Toast.LENGTH_SHORT).show() }
            result.finish()
        }
    }
}

/** Starts watching again after the phone reboots. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        // Android 15 sends this again after a force stop, and then doesn't let the service start: opening the app starts it.
        try { GuardService.start(context) } catch (e: IllegalStateException) { }
    }
}
