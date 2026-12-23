package com.msinfotech.doorman

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.LinearLayout
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import com.google.android.material.appbar.MaterialToolbar

/** Open-source components Doorman uses, with their licenses. */
class LicensesActivity : AppCompatActivity() {
    private data class Lib(val name: String, val license: String, val url: String)

    private val libs = listOf(
        Lib("Tailscale (tsnet)", "BSD-3-Clause", "https://github.com/tailscale/tailscale/blob/main/LICENSE"),
        Lib("ZXing & zxing-android-embedded", "Apache-2.0", "https://github.com/journeyapps/zxing-android-embedded/blob/master/COPYING"),
        Lib("AndroidX & Material Components", "Apache-2.0", "https://github.com/material-components/material-components-android/blob/master/LICENSE"),
        Lib("Material Icons", "Apache-2.0", "https://github.com/google/material-design-icons/blob/master/LICENSE"),
        Lib("Kotlin & kotlinx.coroutines", "Apache-2.0", "https://github.com/Kotlin/kotlinx.coroutines/blob/master/LICENSE.txt"),
        Lib("Termux terminal-view & terminal-emulator", "Apache-2.0", "https://github.com/termux/termux-app/blob/v0.118.3/LICENSE.md"),
        Lib("Device maker names (MAC prefixes)", "Wireshark manuf list (GPL-2.0)", "https://www.wireshark.org/"),
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true }
        root.addView(MaterialToolbar(this).apply {
            title = "Open-source licenses"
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

        body.card {
            libs.forEach { l ->
                row(l.name, l.license, trailing = "View") {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(l.url)))
                }
            }
            note("Doorman uses these components under their licenses. Thanks to their authors.")
        }
    }
}
