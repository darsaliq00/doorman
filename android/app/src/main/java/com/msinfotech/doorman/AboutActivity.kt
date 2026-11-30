package com.msinfotech.doorman

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.Gravity
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import com.google.android.material.appbar.MaterialToolbar

/** About: app version, the author and credits. */
class AboutActivity : AppCompatActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
        }
        root.addView(MaterialToolbar(this).apply {
            title = "About"
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            setNavigationOnClickListener { finish() }
        })
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(24))
        }
        root.addView(NestedScrollView(this).apply { addView(body) },
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)

        val version = packageManager.getPackageInfo(packageName, 0).versionName

        // App header
        body.addView(ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(96), dp(96)).apply {
                gravity = Gravity.CENTER_HORIZONTAL; topMargin = dp(16)
            }
        })
        body.addView(TextView(this).apply {
            text = getString(R.string.app_name)
            gravity = Gravity.CENTER
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineMedium)
            setPadding(0, dp(8), 0, 0)
        })
        body.addView(TextView(this).apply {
            text = "Version $version\nManage your OpenWrt router from anywhere, privately."
            gravity = Gravity.CENTER
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
            alpha = 0.75f
            setPadding(0, dp(4), 0, dp(12))
        })

        body.sectionTitle("Made by")
        body.card {
            row(AUTHOR_NAME, "github.com/$AUTHOR_GITHUB", trailing = "Open", icon = R.drawable.ic_github) {
                open("https://github.com/$AUTHOR_GITHUB")
            }
            row("Buy me a coffee", "Doorman is free and open source. If it helps you, you can support its development",
                trailing = "Support") { open("https://buymeacoffee.com/$AUTHOR_GITHUB") }
            row("License: GPL-3.0-or-later", "Free software: you may change and share it; forks must stay open source " +
                "and keep this author credit") { open("https://www.gnu.org/licenses/gpl-3.0.html") }
        }

        body.sectionTitle("Doorman Pro")
        body.card {
            if (Pro.isPro(this@AboutActivity)) row("Pro is unlocked", "Thanks for supporting Doorman")
            else row("Unlock Pro", "One-time, no subscription", trailing = "See") {
                startActivity(Intent(this@AboutActivity, UpgradeActivity::class.java))
            }
        }

        body.sectionTitle("Built with")
        body.card {
            row("Tailscale", "Private connection to your router (tsnet)") { open("https://tailscale.com") }
            row("OpenWrt", "The router firmware Doorman runs on") { open("https://openwrt.org") }
            row("ZXing", "QR codes") { open("https://github.com/journeyapps/zxing-android-embedded") }
            row("Open-source licenses", "The components Doorman uses") {
                startActivity(Intent(this@AboutActivity, LicensesActivity::class.java))
            }
            note("Written with help from Claude, Anthropic's AI assistant.")
        }
    }

    private fun open(url: String) = startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))

    companion object {
        const val AUTHOR_NAME = "Mohammad Saliq"
        const val AUTHOR_GITHUB = "darsaliq00"
    }
}
