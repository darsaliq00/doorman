package com.msinfotech.doorman

import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.lifecycle.lifecycleScope
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The Store tab: software for the router, laid out like an app store.
 * Home (storage, Top picks, updates, categories, featured rows), a category's
 * full list, search results, Installed and Updates.
 */
class StorePage(a: MainActivity) : Page(a) {
    private enum class Mode { HOME, INSTALLED, UPDATES, CATEGORY, SEARCH }

    private var mode = Mode.HOME
    private var query = ""
    private var categoryId = ""
    private var data: JSONObject? = null

    private val canChange get() = a.role != "viewer"

    // Live progress: views of each package row and of the queue card, updated
    // in place on every poll instead of redrawing the page.
    private class RowRef(val status: TextView, val bar: LinearProgressIndicator, val btn: MaterialButton)
    private val rows = HashMap<String, MutableList<RowRef>>()
    private var queueCard: Triple<TextView, LinearProgressIndicator, TextView>? = null

    init {
        PkgQueue.listeners += { j -> if (a.current === this) onQueue(j) }
        PkgQueue.finishedListeners += { j ->
            Cache.clear(a)
            force = true
            val items = j.optJSONArray("items")?.objects().orEmpty()
            val bad = items.count { it.optString("state") == "failed" }
            a.toast(if (bad == 0 && j.optString("state") == "done") "Done" else "Some packages didn't install: see Details")
            if (a.current === this) a.refresh()
        }
    }

    override suspend fun load() {
        // Store pages change rarely: reuse what was loaded in the last 30
        // minutes (also across app restarts for the home page). Pull down to
        // reload; installing or removing something clears the cache.
        val key = cacheKey()
        val hit = if (force) null else Cache.get(a, key)
        force = false
        if (hit != null) { data = hit; return }
        data = when (mode) {
            Mode.HOME -> a.api.get("pkg_home")
            Mode.INSTALLED -> a.api.get("pkg_installed")
            Mode.UPDATES -> a.api.get("pkg_updates")
            Mode.CATEGORY -> a.api.get("pkg_category", "id=" + Uri.encode(categoryId) + "&n=300")
            Mode.SEARCH -> a.api.get("pkg_search", "q=" + Uri.encode(query) + "&n=100")
        }
        data?.takeIf { !it.has("error") }?.let { Cache.put(a, key, it, disk = mode == Mode.HOME) }
        // A queue started elsewhere (Router page, another phone): pick it up.
        if (!PkgQueue.running) PkgQueue.resume(a)
    }

    private fun cacheKey() = "${Prefs(a).current?.id}|$mode|$query|$categoryId"

    /** Store pages loaded recently, in memory and (home page) on disk. */
    object Cache {
        private const val MAX_AGE = 30 * 60 * 1000L
        private val mem = HashMap<String, Pair<Long, JSONObject>>()

        private fun file(c: android.content.Context, key: String) =
            java.io.File(c.cacheDir, "store_" + key.hashCode().toUInt().toString(16) + ".json")

        fun get(c: android.content.Context, key: String): JSONObject? {
            val now = System.currentTimeMillis()
            mem[key]?.let { (t, d) -> if (now - t < MAX_AGE) return d }
            val f = file(c, key)
            if (f.exists() && now - f.lastModified() < MAX_AGE)
                return try { JSONObject(f.readText()).also { mem[key] = f.lastModified() to it } } catch (e: Exception) { null }
            return null
        }

        fun put(c: android.content.Context, key: String, d: JSONObject, disk: Boolean) {
            mem[key] = System.currentTimeMillis() to d
            if (disk) try { file(c, key).writeText(d.toString()) } catch (e: Exception) {}
        }

        fun clear(c: android.content.Context) {
            mem.clear()
            c.cacheDir.listFiles { f -> f.name.startsWith("store_") }?.forEach { it.delete() }
        }
    }

    /** Show the results for [q] when the Store opens next (the title bar search). */
    fun searchFor(q: String) { mode = Mode.SEARCH; query = q; categoryId = ""; data = null }

    private fun go(m: Mode, q: String = "", cat: String = "") {
        mode = m; query = q; categoryId = cat; data = null
        a.redraw(); a.refresh()
    }

    override fun render(root: LinearLayout) {
        rows.clear(); queueCard = null
        errorCard(root)
        searchBar(root)
        chips(root)
        queueCardView(root)
        val d = data ?: run { root.card { row("Loading the store…", "Asking your router what it can install") }; return }
        if (d.has("error")) { root.card { row(d.optString("error")) }; return }
        when (mode) {
            Mode.HOME -> home(root, d)
            Mode.INSTALLED -> list(root, "Installed", d.optJSONArray("packages")?.objects().orEmpty())
            Mode.UPDATES -> updates(root, d)
            Mode.CATEGORY -> {
                backRow(root, "${d.optString("icon")}  ${d.optString("title")} · ${d.optInt("total")}")
                list(root, null, d.optJSONArray("packages")?.objects().orEmpty())
            }
            Mode.SEARCH -> {
                backRow(root, "Results for \"$query\"")
                val r = d.optJSONArray("results")?.objects().orEmpty()
                if (r.isEmpty()) root.card { row("Nothing found", "Try another word, or browse the categories.") }
                else list(root, null, r)
            }
        }
    }

    // --- Top of the page: search and the Discover / Installed / Updates chips ---

    private fun searchBar(root: LinearLayout) {
        val til = TextInputLayout(a, null, com.google.android.material.R.attr.textInputOutlinedStyle).apply {
            hint = "Search packages"
            setStartIconDrawable(R.drawable.ic_search_24)
            endIconMode = TextInputLayout.END_ICON_CLEAR_TEXT
            setPadding(a.dp(4), a.dp(4), a.dp(4), 0)
        }
        val et = TextInputEditText(til.context).apply {
            setText(if (mode == Mode.SEARCH) query else "")
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setSingleLine()
            setOnEditorActionListener { v, id, ev ->
                val enter = id == EditorInfo.IME_ACTION_SEARCH ||
                    (ev?.keyCode == android.view.KeyEvent.KEYCODE_ENTER && ev.action == android.view.KeyEvent.ACTION_DOWN)
                if (!enter) return@setOnEditorActionListener false
                val q = v.text.toString().trim()
                if (q.length < 2) { a.toast("Type at least 2 letters"); return@setOnEditorActionListener true }
                a.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(v.windowToken, 0)
                if (!(mode == Mode.SEARCH && q == query)) go(Mode.SEARCH, q = q)
                true
            }
        }
        til.addView(et)
        root.addView(til)
    }

    private fun chips(root: LinearLayout) {
        val updatesCount = data?.takeIf { mode == Mode.HOME }?.optJSONArray("updates")?.length() ?: lastUpdates
        if (mode == Mode.HOME) lastUpdates = updatesCount
        val group = ChipGroup(a).apply {
            isSingleSelection = true
            setPadding(a.dp(6), a.dp(4), a.dp(6), 0)
        }
        fun chip(text: String, m: Mode) = Chip(a, null, com.google.android.material.R.attr.chipStyle).apply {
            this.text = text
            isCheckable = true
            isChecked = mode == m || (m == Mode.HOME && (mode == Mode.CATEGORY || mode == Mode.SEARCH))
            setOnClickListener { if (mode != m) go(m) else isChecked = true }
        }
        group.addView(chip("Discover", Mode.HOME))
        group.addView(chip("Installed", Mode.INSTALLED))
        group.addView(chip(if (updatesCount > 0) "Updates · $updatesCount" else "Updates", Mode.UPDATES))
        root.addView(group)
    }

    private var lastUpdates = 0

    private fun backRow(root: LinearLayout, title: String) {
        root.addView(TextView(a).apply {
            text = "‹  $title"
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium)
            setTextColor(a.attrColor(androidx.appcompat.R.attr.colorPrimary))
            setPadding(a.dp(8), a.dp(14), a.dp(8), a.dp(6))
            setOnClickListener { go(Mode.HOME) }
        })
    }

    // --- Home ---

    private fun home(root: LinearLayout, d: JSONObject) {
        d.optJSONObject("storage")?.let { storageCard(root, it) }

        updatesAllowed = d.optBoolean("updates_allowed", true)
        val updates = d.optJSONArray("updates")?.objects().orEmpty()
        if (updates.isNotEmpty() && updatesAllowed) {
            sectionHeader(root, "Updates for you", "See all") { go(Mode.UPDATES) }
            carousel(root, updates.take(12))
        }

        val top = d.optJSONArray("top")?.objects().orEmpty()
        if (top.isNotEmpty()) {
            sectionHeader(root, "Top picks", null, null)
            carousel(root, top)
        }

        val cats = d.optJSONArray("categories")?.objects().orEmpty()
        if (cats.isNotEmpty()) {
            sectionHeader(root, "Categories", null, null)
            categoryGrid(root, cats)
        }

        d.optJSONArray("groups")?.objects()?.forEach { g ->
            sectionHeader(root, g.optString("title"), null, null)
            carousel(root, g.optJSONArray("packages")?.objects().orEmpty())
        }

        root.addView(TextView(a).apply {
            text = "%,d packages from OpenWrt's repositories · %s".format(d.optInt("total"), d.optString("manager"))
            alpha = 0.6f; gravity = Gravity.CENTER
            setPadding(a.dp(8), a.dp(16), a.dp(8), a.dp(4))
        })
        if (canChange) root.card {
            buttons("Refresh package list" to { start("pkg_refresh", "catalogue", "Refreshing the package list") }, outlined = true)
        }
    }

    private fun storageCard(root: LinearLayout, s: JSONObject) {
        val total = s.optLong("total_kb"); val free = s.optLong("free_kb"); val used = s.optLong("used_kb")
        root.card {
            row("Router storage", "${formatBytes(free * 1024)} free of ${formatBytes(total * 1024)}")
            addView(LinearProgressIndicator(a).apply {
                isIndeterminate = false
                max = 100
                progress = if (total > 0) (used * 100 / total).toInt() else 0
                trackCornerRadius = a.dp(4)
                trackThickness = a.dp(8)
                layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
                    .apply { setMargins(a.dp(18), 0, a.dp(18), a.dp(14)) }
            })
        }
    }

    private fun sectionHeader(root: LinearLayout, title: String, action: String?, onAction: (() -> Unit)?) {
        val row = LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(a.dp(8), a.dp(16), a.dp(8), a.dp(6))
        }
        row.addView(TextView(a).apply {
            text = title
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium)
            setTypeface(typeface, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        })
        if (action != null && onAction != null) row.addView(TextView(a).apply {
            text = "$action  ›"
            setTextColor(a.attrColor(androidx.appcompat.R.attr.colorPrimary))
            setOnClickListener { onAction() }
        })
        root.addView(row)
    }

    /** A sideways-scrolling row of app tiles. */
    private fun carousel(root: LinearLayout, items: List<JSONObject>) {
        val strip = LinearLayout(a).apply { orientation = LinearLayout.HORIZONTAL; setPadding(a.dp(4), 0, a.dp(4), 0) }
        items.forEach { strip.addView(tile(it)) }
        root.addView(HorizontalScrollView(a).apply {
            isHorizontalScrollBarEnabled = false
            addView(strip)
        })
    }

    private fun tile(p: JSONObject): View {
        if (p.has("third_party")) THIRD_PARTY_NAMES += p.optString("name")
        val name = p.optString("name")
        val box = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(a.dp(8), a.dp(8), a.dp(8), a.dp(8))
            layoutParams = LinearLayout.LayoutParams(a.dp(112), LinearLayout.LayoutParams.WRAP_CONTENT)
            val tv = android.util.TypedValue()
            a.theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)
            setBackgroundResource(tv.resourceId)
            setOnClickListener { details(name) }
        }
        box.addView(avatar(name, 72, 22f))
        box.addView(TextView(a).apply {
            text = name; maxLines = 2; ellipsize = TextUtils.TruncateAt.END; gravity = Gravity.CENTER
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyMedium)
            setPadding(0, a.dp(6), 0, 0)
        })
        box.addView(TextView(a).apply {
            text = when {
                p.optJSONObject("update") != null -> "Update"
                p.optBoolean("installed") -> "Installed"
                p.optLong("size") > 0 -> formatBytes(p.optLong("size"))
                else -> ""
            }
            alpha = 0.6f; gravity = Gravity.CENTER
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelSmall)
        })
        return box
    }

    /** Two cards per row, like an app store's category grid. */
    private fun categoryGrid(root: LinearLayout, cats: List<JSONObject>) {
        cats.chunked(2).forEach { pair ->
            val line = LinearLayout(a).apply { orientation = LinearLayout.HORIZONTAL }
            pair.forEach { c ->
                val card = MaterialCardView(a).apply {
                    radius = a.dp(16).toFloat()
                    cardElevation = 0f
                    setCardBackgroundColor(a.attrColor(com.google.android.material.R.attr.colorSurfaceContainer))
                    layoutParams = LinearLayout.LayoutParams(0, a.dp(76), 1f).apply { setMargins(a.dp(4), a.dp(4), a.dp(4), a.dp(4)) }
                    setOnClickListener { go(Mode.CATEGORY, cat = c.optString("id")) }
                }
                val inner = LinearLayout(a).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(a.dp(14), 0, a.dp(10), 0)
                }
                inner.addView(TextView(a).apply { text = c.optString("icon"); textSize = 24f })
                inner.addView(LinearLayout(a).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(a.dp(10), 0, 0, 0)
                    addView(TextView(a).apply {
                        text = c.optString("title"); maxLines = 2; ellipsize = TextUtils.TruncateAt.END
                        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelLarge)
                    })
                    addView(TextView(a).apply {
                        text = "%,d".format(c.optInt("count")); alpha = 0.6f
                        setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelSmall)
                    })
                })
                card.addView(inner)
                line.addView(card)
            }
            if (pair.size == 1) line.addView(View(a), LinearLayout.LayoutParams(0, 1, 1f))
            root.addView(line)
        }
    }

    // --- Lists ---

    private fun list(root: LinearLayout, title: String?, items: List<JSONObject>) {
        if (title != null) root.sectionTitle("$title · ${items.size}")
        if (items.isEmpty()) { root.card { row("Nothing here") }; return }
        root.card { items.forEach { pkgRow(this, it) } }
    }

    /** Package updates are off on the router unless turned on (routers before 3.4 don't say: allowed). */
    private var updatesAllowed = true

    private fun updatesSwitch(root: LinearLayout) {
        root.card {
            row("Package updates are off", "Updating packages one by one can leave a mix of versions that breaks the router " +
                "(it happened on some routers). OpenWrt recommends a firmware upgrade instead: Router → Firmware and backup. " +
                "Installing and removing packages still works.")
            if (a.role == "owner") switchRow("Allow package updates (advanced)", "Only if you know you need a newer package", false) { on ->
                if (on) a.confirm("Allow package updates?", "Mixing package versions can break the router so that it needs a reset. " +
                    "A firmware upgrade is the safe way to get updates. Turn this on anyway?", "Allow") {
                    a.act("Package updates allowed") { a.api.post("pkg_updates_set", JSONObject().put("on", true)) }
                } else a.redraw()
            }
        }
    }

    private fun updates(root: LinearLayout, d: JSONObject) {
        val list = d.optJSONArray("updates")?.objects().orEmpty()
        lastUpdates = list.size
        updatesAllowed = d.optBoolean("allowed", true)
        if (!updatesAllowed) { updatesSwitch(root); if (list.isEmpty()) return }
        if (list.isEmpty()) { root.card { row("Everything is up to date", "No package updates right now.") }; return }
        // Everything except the core system can be updated in one go.
        val safe = list.filter { !it.optBoolean("core") && !it.optBoolean("protected") }.map { it.optString("name") }
        root.card {
            note("Core system packages (kernel, firmware, base files) are left out of \"Update all\": for those use Router → Firmware and backup, a full upgrade is safer than mixing versions.")
            if (canChange && safe.isNotEmpty() && updatesAllowed) buttons("Update all (${safe.size})" to {
                a.confirm("Update ${safe.size} packages?", safe.joinToString(", "), "Update all") {
                    start("pkg_update", safe.joinToString(" "), "Updating ${safe.size} packages")
                }
            })
        }
        root.sectionTitle("Updates · ${list.size}")
        root.card {
            list.forEach { u ->
                val core = u.optBoolean("core")
                pkgRow(this, JSONObject().put("name", u.optString("name"))
                    .put("description", "${u.optString("from")} → ${u.optString("to")}" + if (core) " · core system: prefer a firmware upgrade" else "")
                    .put("installed", true).put("update", JSONObject().put("from", u.optString("from")).put("to", u.optString("to")))
                    .put("protected", u.optBoolean("protected")))
            }
        }
    }

    private fun pkgRow(parent: LinearLayout, p: JSONObject) {
        val name = p.optString("name")
        val row = LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(a.dp(14), a.dp(10), a.dp(10), a.dp(10))
            val tv = android.util.TypedValue()
            a.theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)
            setBackgroundResource(tv.resourceId)
            setOnClickListener { details(name) }
        }
        row.addView(avatar(name, 48, 20f))
        val texts = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(a.dp(12), 0, a.dp(8), 0)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        texts.addView(TextView(a).apply {
            text = name; setTypeface(typeface, Typeface.BOLD)
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodyLarge)
        })
        p.optString("description").takeIf { it.isNotEmpty() }?.let { d ->
            texts.addView(TextView(a).apply {
                text = d; maxLines = 2; ellipsize = TextUtils.TruncateAt.END; alpha = 0.75f
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_BodySmall)
            })
        }
        val meta = listOfNotNull(
            p.optString("version").takeIf { it.isNotEmpty() },
            p.optLong("size").takeIf { it > 0 }?.let { formatBytes(it) },
            if (p.optBoolean("protected")) "core" else null,
            if (p.has("third_party")) "third-party" else null,
        ).joinToString(" · ")
        if (meta.isNotEmpty()) texts.addView(TextView(a).apply {
            text = meta; alpha = 0.55f
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelSmall)
        })
        val status = TextView(a).apply {
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_LabelMedium)
            setTextColor(a.attrColor(androidx.appcompat.R.attr.colorPrimary))
            visibility = View.GONE
        }
        val bar = LinearProgressIndicator(a).apply {
            trackCornerRadius = a.dp(2); setPadding(0, a.dp(4), 0, 0); visibility = View.GONE
        }
        texts.addView(status); texts.addView(bar)
        row.addView(texts)
        val btn = actionButton(p)
        row.addView(btn)
        parent.addView(row)
        val ref = RowRef(status, bar, btn)
        rows.getOrPut(name) { mutableListOf() } += ref
        applyRow(ref, PkgQueue.item(name))
    }

    /** A package row following its queue item: waiting, downloading %, installing, done. */
    private fun applyRow(r: RowRef, it: JSONObject?) {
        val st = it?.optString("state")
        val show = it != null && (st == "queued" || st == "running" || st == "failed" || PkgQueue.running)
        if (!show) { r.status.visibility = View.GONE; r.bar.visibility = View.GONE; return }
        it!!
        r.status.visibility = View.VISIBLE
        r.status.text = PkgQueue.statusText(it)
        val active = st == "queued" || st == "running"
        if (active) {
            val pct = PkgQueue.percent(it)
            val wantIndeterminate = pct == null
            if (r.bar.isIndeterminate != wantIndeterminate) {
                // The bar must be hidden to switch between busy and percentage.
                r.bar.visibility = View.INVISIBLE
                r.bar.isIndeterminate = wantIndeterminate
            }
            r.bar.visibility = View.VISIBLE
            if (pct != null) r.bar.setProgressCompat(pct, true)
        } else r.bar.visibility = View.GONE
        when (st) {
            "queued" -> { r.btn.text = "Cancel"; r.btn.isEnabled = canChange; r.btn.setOnClickListener { cancelQueue() } }
            "running" -> { r.btn.text = PkgQueue.percent(it)?.let { p -> "$p%" } ?: "…"; r.btn.isEnabled = false }
            "done" -> if (it.optString("action") == "remove") { r.btn.text = "Removed"; r.btn.isEnabled = false }
                      else { r.btn.text = "Open"; r.btn.isEnabled = true; r.btn.setOnClickListener { _ -> details(it.optString("name")) } }
            "failed" -> { r.btn.text = "Details"; r.btn.isEnabled = true; r.btn.setOnClickListener { queueDetails() } }
        }
    }

    /** "Installing 2 of 5" card at the top while the router works through the queue. */
    private fun queueCardView(root: LinearLayout) {
        val j = PkgQueue.job ?: return
        if (!PkgQueue.running) return
        root.card(a.attrColor(com.google.android.material.R.attr.colorSecondaryContainer)) {
            val title = TextView(a).apply {
                setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_TitleMedium)
                setPadding(a.dp(18), a.dp(14), a.dp(18), 0)
            }
            val bar = LinearProgressIndicator(a).apply { trackCornerRadius = a.dp(3); setPadding(a.dp(18), a.dp(10), a.dp(18), 0) }
            val sub = TextView(a).apply { setPadding(a.dp(18), a.dp(6), a.dp(18), 0); alpha = 0.8f }
            addView(title); addView(bar); addView(sub)
            if (canChange) buttons("Details" to { queueDetails() }, "Cancel the rest" to { cancelQueue() }, outlined = true)
            else buttons("Details" to { queueDetails() }, outlined = true)
            queueCard = Triple(title, bar, sub)
        }
        updateQueueCard(j)
    }

    private fun updateQueueCard(j: JSONObject) {
        val (title, bar, sub) = queueCard ?: return
        title.text = PkgQueue.title(j)
        val items = j.optJSONArray("items")?.objects().orEmpty()
        val cur = items.firstOrNull { it.optString("state") == "running" }
        sub.text = (cur?.let { PkgQueue.statusText(it) } ?: "Starting…") +
            if (items.size > 1) " · ${j.optInt("percent")}% of everything" else ""
        bar.setProgressCompat(if (items.size > 1) j.optInt("percent") else (cur?.let { PkgQueue.percent(it) } ?: 0), true)
    }

    private fun onQueue(j: JSONObject) {
        // The queue card appears: draw the page again (the scroll position is kept).
        if (j.optString("state") == "running" && queueCard == null) { a.redraw(); return }
        updateQueueCard(j)
        val byName = j.optJSONArray("items")?.objects().orEmpty().associateBy { it.optString("name") }
        for ((name, refs) in rows) refs.forEach { applyRow(it, byName[name]) }
    }

    private fun cancelQueue() {
        a.confirm("Cancel the rest?", "The package being worked on now finishes; the ones still waiting are skipped.", "Cancel the rest") {
            a.lifecycleScope.launch {
                try { a.api.post("pkg_cancel"); a.toast("The rest is cancelled") } catch (e: Exception) { a.toast(e.message ?: "failed") }
            }
        }
    }

    /** The router's own output for the queue, for when something fails. */
    private fun queueDetails() {
        a.lifecycleScope.launch {
            val j = try { a.api.get("pkg_job") } catch (e: Exception) { PkgQueue.job ?: return@launch }
            val out = TextView(a).apply {
                typeface = Typeface.MONOSPACE; textSize = 11f; setPadding(a.dp(20), a.dp(8), a.dp(20), 0)
                text = j.optString("output").trim().ifEmpty { "No output yet." }.takeLast(3500); setTextIsSelectable(true)
            }
            MaterialAlertDialogBuilder(a).setTitle(PkgQueue.title(j))
                .setView(ScrollView(a).apply { addView(out) }).setPositiveButton("Close", null).show()
        }
    }

    private fun actionButton(p: JSONObject): MaterialButton {
        val name = p.optString("name")
        if (p.has("third_party")) THIRD_PARTY_NAMES += name
        val update = p.optJSONObject("update")
        val installed = p.optBoolean("installed")
        val btn = MaterialButton(a, null,
            if (installed && update == null) com.google.android.material.R.attr.materialButtonOutlinedStyle
            else com.google.android.material.R.attr.materialButtonStyle)
        btn.minWidth = 0; btn.minimumWidth = 0
        btn.setPadding(a.dp(14), 0, a.dp(14), 0)
        when {
            update != null -> { btn.text = "Update"; btn.setOnClickListener { confirmUpdate(name, update) } }
            installed -> { btn.text = "Open"; btn.setOnClickListener { details(name) } }
            else -> { btn.text = "Install"; btn.setOnClickListener { confirmInstall(name) } }
        }
        if (!canChange && (update != null || !installed)) btn.isEnabled = false
        return btn
    }

    /** A coloured rounded square with the package's first letter, like an app icon. */
    private fun avatar(name: String, sizeDp: Int, textSp: Float): TextView {
        val palette = intArrayOf(0xFF1E6FD9.toInt(), 0xFF2E7D32.toInt(), 0xFFC77700.toInt(), 0xFF8E24AA.toInt(),
            0xFF00897B.toInt(), 0xFFD81B60.toInt(), 0xFF5D4037.toInt(), 0xFF3949AB.toInt())
        val letter = name.removePrefix("luci-app-").removePrefix("luci-proto-").removePrefix("luci-theme-")
            .removePrefix("luci-").removePrefix("kmod-").firstOrNull()?.uppercaseChar() ?: '?'
        return TextView(a).apply {
            text = letter.toString(); gravity = Gravity.CENTER
            setTextColor(0xFFFFFFFF.toInt()); textSize = textSp; setTypeface(typeface, Typeface.BOLD)
            background = GradientDrawable().apply {
                cornerRadius = a.dp(sizeDp / 3).toFloat()
                setColor(palette[(name.hashCode() and 0x7fffffff) % palette.size])
            }
            layoutParams = LinearLayout.LayoutParams(a.dp(sizeDp), a.dp(sizeDp))
        }
    }

    // --- Details ---

    /** One package's page, from outside the Store (Router → Doorman in the browser). */
    fun openPackage(name: String) = details(name)

    private fun details(name: String) {
        a.lifecycleScope.launch {
            val p = try { a.api.get("pkg_info", "name=" + Uri.encode(name)) } catch (e: Exception) { a.toast(e.message ?: "error"); return@launch }
            if (p.has("error")) { a.toast(p.optString("error")); return@launch }
            val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(a.dp(20), a.dp(4), a.dp(20), 0) }
            val head = LinearLayout(a).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
            head.addView(avatar(name, 56, 22f))
            head.addView(TextView(a).apply {
                text = "${p.optString("version")}\n${formatBytes(p.optLong("size"))} · ${p.optString("license").ifEmpty { "licence not stated" }}"
                setPadding(a.dp(14), 0, 0, 0); alpha = 0.8f
            })
            box.addView(head)
            fun para(t: String, small: Boolean = false) = box.addView(TextView(a).apply {
                text = t; setPadding(0, a.dp(10), 0, 0); if (small) alpha = 0.65f; setTextIsSelectable(true)
            })
            para(p.optString("description").ifEmpty { "No description." })
            p.optJSONArray("depends")?.let { arr ->
                val deps = (0 until arr.length()).joinToString(" ") { arr.optString(it) }.trim()
                if (deps.isNotEmpty()) para("Needs: $deps", small = true)
            }
            val installed = p.optBoolean("installed")
            val update = p.optJSONObject("update")
            if (installed) para("Installed: ${p.optString("installed_version")}" + (update?.let { " · update to ${it.optString("to")}" } ?: ""), small = true)
            if (p.optBoolean("protected")) para("Core package: it can't be removed from the app.", small = true)
            if (p.has("third_party")) { THIRD_PARTY_NAMES += name; para(THIRD_PARTY_NOTE, small = true) }
            p.optJSONObject("storage")?.let { s -> para("Router storage: ${formatBytes(s.optLong("free_kb") * 1024)} free of ${formatBytes(s.optLong("total_kb") * 1024)}", small = true) }
            p.optString("url").takeIf { it.startsWith("http") }?.let { u ->
                box.addView(TextView(a).apply {
                    text = "Website"; setPadding(0, a.dp(12), 0, a.dp(4))
                    setTextColor(a.attrColor(androidx.appcompat.R.attr.colorPrimary))
                    setOnClickListener { a.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(u))) }
                })
            }
            val dlg = MaterialAlertDialogBuilder(a).setTitle(name)
                .setView(ScrollView(a).apply { addView(box) })
                .setNegativeButton("Close", null)
            if (canChange) when {
                update != null -> dlg.setPositiveButton("Update") { _, _ -> confirmUpdate(name, update) }
                !installed -> dlg.setPositiveButton("Install") { _, _ -> confirmInstall(name) }
            }
            if (canChange && installed && !p.optBoolean("protected"))
                dlg.setNeutralButton("Remove") { _, _ -> confirmRemove(name) }
            dlg.show()
        }
    }

    // --- Install / remove / update ---

    /** Shows the router's free storage next to what the package needs. */
    private fun confirmInstall(name: String) {
        a.lifecycleScope.launch {
            val p = try { a.api.get("pkg_info", "name=" + Uri.encode(name)) } catch (e: Exception) { JSONObject() }
            val size = p.optLong("size")
            val s = p.optJSONObject("storage")
            val free = s?.optLong("free_kb")?.times(1024) ?: -1
            val total = s?.optLong("total_kb")?.times(1024) ?: -1
            val fits = free < 0 || size <= 0 || size + 512 * 1024 < free
            val msg = buildString {
                if (size > 0) append("Needs about ${formatBytes(size)} (plus anything it depends on).\n\n")
                if (free >= 0) append("Router storage: ${formatBytes(free)} free of ${formatBytes(total)}.")
                if (!fits) append("\n\nThat's probably not enough space.")
                if (p.has("third_party")) append("\n\n" + THIRD_PARTY_NOTE)
            }
            a.confirm("Install $name?", msg.ifEmpty { "Downloads and installs it on the router." }, "Install") {
                start("pkg_install", name, "Installing $name")
            }
        }
    }

    private fun confirmUpdate(name: String, u: JSONObject) {
        // Doorman's own router package can always be updated.
        if (!updatesAllowed && name != "doorman") {
            a.toast("Package updates are off: see Store → Updates (a firmware upgrade is the safe way)"); return
        }
        a.confirm("Update $name?", "${u.optString("from")} → ${u.optString("to")}" +
            (if (name in THIRD_PARTY_NAMES) "\n\n" + THIRD_PARTY_NOTE else ""), "Update") { start("pkg_update", name, "Updating $name") }
    }

    private companion object {
        const val THIRD_PARTY_NOTE = "Third-party: this comes from its author's GitHub releases, not from OpenWrt, " +
            "and isn't signed by OpenWrt. Install it only if you trust the author."
        // Packages the router marked third-party, as they show up on screen.
        val THIRD_PARTY_NAMES = mutableSetOf<String>()
    }

    private fun confirmRemove(name: String) =
        a.confirm("Remove $name?", "Settings files it created may stay behind. Anything that needs it may stop working.", "Remove") {
            start("pkg_remove", name, "Removing $name")
        }

    private fun start(action: String, name: String, title: String) {
        a.lifecycleScope.launch {
            try {
                val r = a.api.post(action, JSONObject().put("name", name))
                if (r.optBoolean("queued")) a.toast("Added to the queue")
                PkgQueue.watch(a)
                // An older router without the queue: show its output as before.
                delay(700)
                if (PkgQueue.job?.has("items") == false) PkgJob.watchLegacy(a, title)
            } catch (e: Exception) { a.toast(e.message?.take(160) ?: "failed") }
        }
    }
}
