package com.msinfotech.doorman

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.appcompat.app.AppCompatDelegate
import androidx.core.view.WindowCompat

/**
 * Knows whether any Doorman screen is open. With background alerts off, or
 * paused for every router that is reached over the built-in Tailscale,
 * nothing should run while the app is closed: a minute after the last screen
 * goes away, the built-in Tailscale connection is shut down to save battery.
 * It starts again by itself the next time the app talks to a router.
 */
class DoormanApp : Application() {
    private val handler = Handler(Looper.getMainLooper())
    private var started = 0

    private val idleStop = Runnable {
        if (started == 0 && Prefs(this).watched.all { it.direct }) Tailnet.stop()
    }

    override fun onCreate() {
        super.onCreate()
        AppCompatDelegate.setDefaultNightMode(Prefs(this).nightMode)
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                started++
                handler.removeCallbacks(idleStop)
            }

            override fun onActivityStopped(activity: Activity) {
                started = (started - 1).coerceAtLeast(0)
                if (started == 0) AppLock.backgroundAt = android.os.SystemClock.elapsedRealtime()
                if (started == 0) { handler.postDelayed(idleStop, IDLE_MS); Widgets.refreshAll(activity) }
            }

            // Comes from the screen's own super.onCreate, so before it has any content.
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Look.apply(activity)
            override fun onActivityResumed(activity: Activity) {
                // Dark clock and icons in the status bar on a light screen, and the other way round.
                WindowCompat.getInsetsController(activity.window, activity.window.decorView).isAppearanceLightStatusBars = !Look.dark(activity)
                AppLock.resumed(activity)
            }
            override fun onActivityPaused(activity: Activity) { AppLock.paused(activity) }
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    companion object {
        const val IDLE_MS = 60_000L
    }
}
