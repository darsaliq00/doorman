package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** Donations: Cashfree for India (UPI, Indian cards), Buy Me a Coffee elsewhere. */
object Support {
    const val INDIA_URL = "https://payments.cashfree.com/forms/supportdoorman"
    const val COFFEE_URL = "https://buymeacoffee.com/darsaliq00"

    fun pick(c: Context) {
        val options = arrayOf(
            "🇮🇳  India\nUPI, cards and netbanking, through Cashfree",
            "☕  Buy Me a Coffee\nEvery other country: cards and more",
        )
        MaterialAlertDialogBuilder(c)
            .setTitle("Support Doorman")
            .setTiles(options) { _, i -> open(c, if (i == 0) INDIA_URL else COFFEE_URL) }
            .setNegativeButton("Cancel", null)
            .show()
    }

    /** One small card at the bottom of Home, a week after installing, until it is answered. */
    fun card(a: MainActivity, root: LinearLayout) {
        val p = Prefs(a)
        if (p.supportCardDone) return
        val installed = try { a.packageManager.getPackageInfo(a.packageName, 0).firstInstallTime } catch (e: Exception) { return }
        if (System.currentTimeMillis() - installed < WEEK_MS) return
        root.card {
            row("Enjoying Doorman?", "It's free and open source, made by one developer. A coffee helps keep it going.")
            buttons("Support" to { p.supportCardDone = true; pick(a); a.redraw() },
                "No thanks" to {
                    p.supportCardDone = true
                    a.toast("OK. It's always under ⋮ → Support Doorman.")
                    a.redraw()
                })
        }
    }

    private const val WEEK_MS = 7 * 24 * 3600 * 1000L

    private fun open(c: Context, url: String) = c.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
}
