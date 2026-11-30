package com.msinfotech.doorman

import android.os.Bundle
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import com.google.android.material.appbar.MaterialToolbar

/** The "Doorman Pro" screen: what Pro adds, and the one-time unlock. */
class UpgradeActivity : AppCompatActivity() {
    private var billing: Billing? = null
    private lateinit var body: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true }
        root.addView(MaterialToolbar(this).apply {
            title = "Doorman Pro"
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            setNavigationOnClickListener { finish() }
        })
        body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(24))
        }
        root.addView(NestedScrollView(this).apply { addView(body) },
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)

        if (!Pro.isPro(this)) {
            billing = Billing(this).also { b ->
                b.listener = object : Billing.Listener {
                    override fun onChanged() = runOnUiThread { if (Pro.isPro(this@UpgradeActivity)) draw() else draw() }
                }
                b.start { runOnUiThread { draw() } }
            }
        }
        draw()
    }

    private fun draw() {
        body.removeAllViews()
        val pro = Pro.isPro(this)

        body.addView(TextView(this).apply {
            text = if (pro) "Doorman Pro is unlocked 🎉" else "Doorman Pro"
            gravity = Gravity.CENTER
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineMedium)
            setPadding(0, dp(16), 0, dp(4))
        })
        body.addView(TextView(this).apply {
            text = if (pro) "Thanks for supporting Doorman." else "A one-time unlock. No subscription."
            gravity = Gravity.CENTER
            alpha = 0.75f
            setPadding(0, 0, 0, dp(12))
        })

        body.sectionTitle(if (pro) "You have" else "Pro adds")
        body.card {
            Pro.FEATURES.forEach { f -> row(f.title, proDetail(f)) }
        }

        body.sectionTitle("Always free")
        body.card {
            row("Everything else", "Approve/block devices, pause, schedules, connection health, alerts, people & roles, activity log, ad blocking, several routers, WiFi & guest WiFi, backups, diagnostics")
        }

        if (!pro) {
            val price = billing?.price
            body.card {
                buttons((if (price != null) "Unlock Pro — $price" else "Unlock Pro") to { buy() })
                note("Paid once through Google Play. Works on all your Android devices signed in to the same Google account.")
                row("Restore purchase", "Already bought it? Tap to restore") { billing?.restore() }
            }
            if (Pro.devUnlockAllowed(this)) body.card(color(R.color.waiting_bg)) {
                switchRow("Test unlock (developer)", "Only on sideloaded builds; off on Google Play", Prefs(this@UpgradeActivity).devPro) { on ->
                    Prefs(this@UpgradeActivity).devPro = on
                    draw()
                }
            }
        }
    }

    private fun buy() {
        val b = billing
        if (b == null || !b.launchPurchase(this)) {
            toast(if (Pro.devUnlockAllowed(this)) "Google Play Billing needs a Play install. Use the test switch below for now."
                  else "Couldn't start the purchase. Try again from the Play version.")
        }
    }

    private fun proDetail(f: Pro.Feature) = when (f) {
        Pro.Feature.LUCI -> "The full OpenWrt web interface, in the app, already logged in"
        Pro.Feature.TERMINAL -> "A root shell on the router"
        Pro.Feature.BUFFERBLOAT -> "Test lag under load and auto-tune SQM"
    }

    override fun onResume() { super.onResume(); billing?.restore() }
    override fun onDestroy() { billing?.stop(); super.onDestroy() }
}
