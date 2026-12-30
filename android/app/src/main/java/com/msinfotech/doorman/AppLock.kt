package com.msinfotech.doorman

import android.app.Activity
import android.content.Context
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import com.google.android.material.button.MaterialButton
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.lang.ref.WeakReference
import kotlin.coroutines.resume

/**
 * Fingerprint / face lock (falls back to the phone's PIN, pattern or password).
 *   app     - the whole app: asks when it opens and when it comes back after a
 *             minute in the background; the screen stays covered until then.
 *   actions - the app opens freely, but anything that changes the router
 *             (approve, block, pause, limits, settings...) asks first.
 * Every router change goes through Api.post, which calls check(); widgets, the
 * quick settings tile and notification buttons can't prompt, so they are
 * refused while locked (notification buttons open the app instead).
 */
object AppLock {
    const val OFF = "off"
    const val APP = "app"
    const val ACTIONS = "actions"
    private const val AUTH = BIOMETRIC_WEAK or DEVICE_CREDENTIAL
    private const val GRACE_MS = 60_000L

    /** Requests that change nothing on the router. */
    private val SAFE = setOf("confirm", "revert", "uplink_scan", "wifi_scan", "diagnostics", "terminal_stop", "page_close", "smart_find", "speedtest", "bloat_test", "mesh_link_close", "jack_blink")

    @Volatile private var unlockedAt = 0L
    @Volatile var backgroundAt = 0L
    private var current: WeakReference<FragmentActivity>? = null
    private var prompting = false

    fun mode(c: Context): String = Prefs(c).lockMode
    fun on(c: Context) = mode(c) != OFF

    /** Can this phone check the owner (fingerprint, face or a screen lock set up)? */
    fun available(c: Context) = BiometricManager.from(c).canAuthenticate(AUTH) == BiometricManager.BIOMETRIC_SUCCESS

    private fun now() = SystemClock.elapsedRealtime()

    /** Whole-app mode: unlocked, and not back from more than a minute away. */
    private fun appUnlocked(): Boolean {
        if (unlockedAt == 0L) return false
        val bg = backgroundAt
        return bg == 0L || bg < unlockedAt || now() - bg < GRACE_MS
    }

    private fun unlocked(c: Context) = when (mode(c)) {
        OFF -> true
        APP -> appUnlocked()
        else -> unlockedAt > 0 && now() - unlockedAt < GRACE_MS
    }

    // --- Activity hooks (DoormanApp) ---

    fun resumed(a: Activity) {
        val f = a as? FragmentActivity ?: return
        current = WeakReference(f)
        if (mode(a) == APP && !appUnlocked()) cover(f)
        else uncover(f)
    }

    fun paused(a: Activity) { if (current?.get() === a) current = null }

    // --- Whole-app cover ---

    private const val COVER_TAG = "doorman_lock_cover"

    private fun cover(a: FragmentActivity) {
        val root = a.findViewById<ViewGroup>(android.R.id.content) ?: return
        if (root.findViewWithTag<View>(COVER_TAG) == null) {
            val box = LinearLayout(a).apply {
                orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
                setPadding(a.dp(32), a.dp(32), a.dp(32), a.dp(32))
                addView(TextView(a).apply {
                    text = "Doorman is locked"; gravity = Gravity.CENTER
                    setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineSmall)
                })
                addView(MaterialButton(a).apply {
                    text = "Unlock"
                    layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                        .apply { topMargin = a.dp(20) }
                    setOnClickListener { promptApp(a) }
                })
            }
            val cover = FrameLayout(a).apply {
                tag = COVER_TAG
                isClickable = true; isFocusable = true
                val tv = android.util.TypedValue()
                a.theme.resolveAttribute(android.R.attr.colorBackground, tv, true)
                setBackgroundColor(tv.data)
                addView(box, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            }
            root.addView(cover, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
        promptApp(a)
    }

    private fun uncover(a: Activity) {
        val root = a.findViewById<ViewGroup>(android.R.id.content) ?: return
        root.findViewWithTag<View>(COVER_TAG)?.let { root.removeView(it) }
    }

    private fun promptApp(a: FragmentActivity) {
        prompt(a, "Unlock Doorman", null) { ok -> if (ok) uncover(a) }
    }

    // --- Prompt ---

    private val waiting = mutableListOf<(Boolean) -> Unit>()

    // One prompt at a time: a second request (e.g. a notification action while
    // the whole-app prompt is up) waits for the same answer.
    private fun prompt(a: FragmentActivity, title: String, subtitle: String?, done: (Boolean) -> Unit) {
        if (!available(a)) {
            // The phone's screen lock was removed after the lock was turned on:
            // nothing can check the owner, so don't lock them out of their router.
            unlockedAt = now(); done(true); return
        }
        waiting += done
        if (prompting) return
        prompting = true
        fun finish(ok: Boolean) {
            prompting = false
            if (ok) { unlockedAt = now(); backgroundAt = 0L }
            val w = waiting.toList(); waiting.clear()
            w.forEach { it(ok) }
        }
        val p = BiometricPrompt(a, ContextCompat.getMainExecutor(a), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = finish(true)
            override fun onAuthenticationError(code: Int, msg: CharSequence) = finish(false)
        })
        p.authenticate(BiometricPrompt.PromptInfo.Builder().setTitle(title)
            .apply { if (subtitle != null) setSubtitle(subtitle) }
            .setAllowedAuthenticators(AUTH).build())
    }

    /** Ask now (on screen), e.g. before changing the lock itself. */
    fun verify(a: FragmentActivity, title: String, onOk: () -> Unit) {
        if (!on(a)) { onOk(); return }
        prompt(a, title, null) { if (it) onOk() }
    }

    /** Screens that show the router's token or set one up: owner only. */
    fun guardScreen(a: FragmentActivity) {
        if (mode(a) != ACTIONS || unlocked(a)) return
        prompt(a, "Confirm it's you", "To open router settings") { if (!it) a.finish() }
    }

    /** Called by Api.post before a change. Throws if the owner isn't confirmed. */
    suspend fun check(c: Context, action: String) {
        if (action in SAFE || unlocked(c)) return
        val a = current?.get() ?: throw IllegalStateException("Doorman is locked: open the app to do this")
        val ok = withContext(Dispatchers.Main) {
            suspendCancellableCoroutine { cont ->
                prompt(a, "Confirm it's you", "Needed to change the router") { if (cont.isActive) cont.resume(it) }
            }
        }
        if (!ok) throw IllegalStateException("Not confirmed, nothing was changed")
    }

    /** Router → App lock. */
    fun settings(a: MainActivity) {
        if (!available(a)) {
            MaterialAlertDialogBuilder(a).setTitle("App lock")
                .setMessage("Set up a fingerprint, face unlock or a screen lock (PIN, pattern or password) on this phone first, then come back.")
                .setPositiveButton("OK", null).show()
            return
        }
        val modes = arrayOf(OFF, APP, ACTIONS)
        val labels = arrayOf("Off", "Lock the whole app", "Ask only for approvals and changes")
        var pick = modes.indexOf(mode(a)).coerceAtLeast(0)
        MaterialAlertDialogBuilder(a).setTitle("App lock")
            .setSingleChoiceItems(labels, pick) { _, i -> pick = i }
            .setMessage(null)
            .setPositiveButton("Save") { _, _ ->
                val m = modes[pick]
                if (m == mode(a)) return@setPositiveButton
                // Changing the lock always needs the owner (so it can't just be turned off).
                prompt(a, "Confirm it's you", "To change the app lock") { ok ->
                    if (ok) { Prefs(a).lockMode = m; a.toast(when (m) {
                        APP -> "Doorman now asks for your fingerprint when it opens"
                        ACTIONS -> "Doorman now asks for your fingerprint before changes"
                        else -> "App lock is off" }); a.redraw() }
                }
            }
            .setNegativeButton("Cancel", null).show()
    }
}
