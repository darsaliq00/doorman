package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** Donations: Cashfree for India (UPI, Indian cards), Buy Me a Coffee elsewhere. And the user groups. */
object Support {
    const val INDIA_URL = "https://payments.cashfree.com/forms/supportdoorman"
    const val COFFEE_URL = "https://buymeacoffee.com/darsaliq00"

    const val TELEGRAM_URL = "https://t.me/+7fkhOTq1YRUyNWU1"
    const val DISCORD_URL = "https://discord.gg/4DKrTpKwc5"

    /** Buttons to the places where users help each other. */
    fun communityCard(root: LinearLayout) {
        val c = root.context
        root.sectionTitle("Community")
        root.card {
            row("Join the community", "Help, ideas and news about Doorman, on Discord. There is a Telegram group too")
            buttons("Join the Discord" to { open(c, DISCORD_URL) })
            buttons("Telegram group" to { open(c, TELEGRAM_URL) }, outlined = true)
        }
    }

    /** The same choice from the search. */
    fun community(c: Context) {
        MaterialAlertDialogBuilder(c)
            .setTitle("Community")
            .setTiles(arrayOf("Discord\nThe main place: help, ideas and news", "Telegram\nGroup chat")) { _, i -> open(c, if (i == 0) DISCORD_URL else TELEGRAM_URL) }
            .setNegativeButton("Cancel", null)
            .show()
    }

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

    /**
     * Once after installing and after every update, in the GitHub build: Android is starting to ask for extra steps
     * to install apps from outside Google Play (developer verification), so
     * Doorman should be on Google Play too. The F-Droid build doesn't ask.
     */
    fun askForPlay(a: MainActivity) {
        val p = Prefs(a)
        if (!BuildConfig.SELF_UPDATE || p.playAskedVersion == BuildConfig.VERSION_CODE || !p.configured) return
        p.playAskedVersion = BuildConfig.VERSION_CODE
        MaterialAlertDialogBuilder(a)
            .setTitle("Help bring Doorman to Google Play")
            .setMessage("Android is starting to ask for extra steps to install apps from outside Google Play. " +
                "Doorman stays on GitHub, and comes to F-Droid in a few months, but many people find Google Play easier. " +
                "Getting there takes a developer account and a testing period.\n\n" +
                "Doorman stays free and open source, with no paid features and no ads. " +
                "If it helps you, a small donation helps bring it to Google Play.")
            .setPositiveButton("Support") { _, _ -> pick(a) }
            .setNegativeButton("Not now") { _, _ -> a.toast("OK. It's always under ⋮ → Support Doorman.") }
            .show()
    }

    private const val WEEK_MS = 7 * 24 * 3600 * 1000L

    private fun open(c: Context, url: String) = c.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
}
