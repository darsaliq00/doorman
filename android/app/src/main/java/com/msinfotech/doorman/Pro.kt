package com.msinfotech.doorman

import android.content.Context
import android.os.Build

/**
 * Free vs Pro. Free: WiFi and guest WiFi, one router, LuCI, and the basic
 * router tools. Pro (one-time unlock): managing devices, connection health,
 * several routers, people and roles, activity log, terminal, ad blocking,
 * bufferbloat auto-SQM, and the extra router alerts.
 *
 * The real "is this user Pro?" answer comes from Google Play Billing (see
 * [Billing]), ideally confirmed by a licence server ([Billing.verifyHook]).
 * Nothing security-critical hangs on this flag: the router checks its own
 * token, so unlocking Pro in a cracked app still can't touch anyone's router.
 */
object Pro {
    /** The paid features. Everything else is free. */
    enum class Feature(val title: String) {
        LUCI("Full router settings (LuCI)"),
        TERMINAL("Terminal"),
        BUFFERBLOAT("Bufferbloat auto-SQM"),
    }

    val FEATURES = Feature.entries

    fun isPro(c: Context): Boolean {
        val p = Prefs(c)
        if (p.proEntitled) return true
        return devUnlockAllowed(c) && p.devPro
    }

    /**
     * A test hatch so Pro can be previewed before Billing is live. It only
     * works when the app was NOT installed from Google Play, so it disables
     * itself automatically on a real Play install.
     */
    fun devUnlockAllowed(c: Context): Boolean = installer(c) != "com.android.vending"

    private fun installer(c: Context): String? = try {
        val pm = c.packageManager
        if (Build.VERSION.SDK_INT >= 30) pm.getInstallSourceInfo(c.packageName).installingPackageName
        else @Suppress("DEPRECATION") pm.getInstallerPackageName(c.packageName)
    } catch (e: Exception) { null }
}
