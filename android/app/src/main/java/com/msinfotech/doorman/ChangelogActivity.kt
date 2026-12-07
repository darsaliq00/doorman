package com.msinfotech.doorman

import android.os.Bundle
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL

/**
 * What's new: every release's notes. Read from GitHub when the phone is
 * online, otherwise from the copy bundled in the app (assets/changelog.json).
 */
class ChangelogActivity : AppCompatActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true }
        root.addView(MaterialToolbar(this).apply {
            title = "What's new"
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

        show(body, bundled(), online = false)
        lifecycleScope.launch {
            val live = try { fetch() } catch (e: Exception) { null } ?: return@launch
            if (live.length() > 0) show(body, live, online = true)
        }
    }

    private fun show(body: LinearLayout, releases: JSONArray, online: Boolean) {
        body.removeAllViews()
        for (i in 0 until releases.length()) {
            val r = releases.getJSONObject(i)
            val date = r.optString("published_at").take(10)
            body.sectionTitle(r.optString("tag_name").removePrefix("v") + if (date.isNotEmpty()) "  ·  $date" else "")
            body.card {
                addView(TextView(context).apply {
                    text = clean(r.optString("body")).ifEmpty { "No notes." }
                    setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
                    setPadding(dp(16), dp(12), dp(16), dp(12))
                    setTextIsSelectable(true)
                })
            }
        }
        if (!online) body.note("Showing the notes bundled with this app; newer ones load when the phone is online.")
    }

    /** Release notes are Markdown; show them as plain text. */
    private fun clean(md: String) = md.replace("\r", "")
        .replace(Regex("(?m)^#+\\s*"), "")
        .replace(Regex("(?m)^\\s*[-*]\\s+"), "• ")
        .replace(Regex("[*`]"), "")
        .replace(Regex("\\[([^\\]]+)]\\([^)]+\\)"), "$1")
        .replace(Regex("\n{3,}"), "\n\n")
        .trim()

    private fun bundled(): JSONArray = try {
        JSONArray(assets.open("changelog.json").bufferedReader().use { it.readText() })
    } catch (e: Exception) { JSONArray() }

    private suspend fun fetch(): JSONArray = withContext(Dispatchers.IO) {
        val c = URL("https://api.github.com/repos/${AboutActivity.AUTHOR_GITHUB}/doorman/releases?per_page=50")
            .openConnection() as HttpURLConnection
        c.connectTimeout = 10_000; c.readTimeout = 15_000
        c.setRequestProperty("Accept", "application/vnd.github+json")
        try { JSONArray(c.inputStream.bufferedReader().use { it.readText() }) } finally { c.disconnect() }
    }
}
