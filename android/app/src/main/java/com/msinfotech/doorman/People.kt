package com.msinfotech.doorman

import android.graphics.Bitmap
import android.widget.ImageView
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import org.json.JSONArray
import org.json.JSONObject

private const val NEEDS_440 = "This needs Doorman 4.4.0 on the router: Router → Check for updates."

/** Router → People: who may use the app here, and what they may do. Only the owner gets here. */
class PeoplePage(a: MainActivity) : SubPage(a) {
    override val title = "People"
    private var data: JSONObject? = null

    override suspend fun load() { data = a.api.get("users") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        val access = Access.of(d)
        root.card {
            d.optJSONArray("users")?.objects().orEmpty().forEach { u ->
                if (u.optString("id") == "owner") row("You (owner)", "Everything, including people", icon = R.drawable.ic_m_group)
                else row(u.optString("name"), access.text(u), icon = R.drawable.ic_m_group) { menu(u, access) }
            }
        }
        root.buttons("Invite someone" to { a.openSub(AccessPage(a, access, null)) })
        root.note("Everyone also needs a way to reach the router over Tailscale: invite them to your tailnet, " +
            "or share just the router with them from the Tailscale admin page (Share node).")
        if (access.old) root.note("Choosing single permissions, and the Helper role: $NEEDS_440")
    }

    private fun menu(u: JSONObject, access: Access) {
        val id = u.optString("id"); val name = u.optString("name")
        val remove = {
            a.confirm("Remove $name?", "Their Doorman app stops working with this router at once.", "Remove") {
                a.act("Removed") { a.api.post("user_del", JSONObject().put("id", id)) }
            }
        }
        if (access.old) { remove(); return }
        MaterialAlertDialogBuilder(a).setTitle(name)
            .setTiles(arrayOf("What $name can do\n${access.text(u)}", "Rename", "Remove\nTheir app stops working with this router")) { _, i ->
                when (i) {
                    0 -> a.openSub(AccessPage(a, access, u))
                    1 -> a.formDialog("Rename", listOf(Triple("Name", name, TEXT))) { (n) ->
                        a.act("Renamed") { a.api.post("user_set", JSONObject().put("id", id).put("name", n)) }
                    }
                    else -> remove()
                }
            }
            .setNegativeButton("Close", null).show()
    }
}

/** What the owner can allow, as the router lists it: every permission, and ready-made sets of them. */
class Access private constructor(val perms: List<Perm>, val sets: List<Ready>, val old: Boolean) {
    /** [strong]: with it someone can take over the whole router. */
    class Perm(val id: String, val title: String, val text: String, val strong: Boolean)
    class Ready(val id: String, val title: String, val text: String, val perms: Set<String>)

    /** One line about someone. */
    fun text(u: JSONObject): String {
        val role = u.optString("role")
        sets.firstOrNull { it.id == role }?.let { return "${it.title}: ${it.text.replaceFirstChar { c -> c.lowercase() }}" }
        val mine = u.optJSONArray("perms")?.strings().orEmpty()
        return if (mine.isEmpty()) "Can only look" else perms.filter { it.id in mine }.joinToString(", ") { it.title }
    }

    companion object {
        fun of(users: JSONObject): Access {
            val perms = users.optJSONArray("permissions")?.objects().orEmpty()
                .map { Perm(it.optString("id"), it.optString("title"), it.optString("text"), it.optBoolean("strong")) }
            val sets = users.optJSONArray("roles")?.objects().orEmpty()
                .map { Ready(it.optString("id"), it.optString("title"), it.optString("text"), it.optJSONArray("perms")?.strings().orEmpty().toSet()) }
            if (perms.isNotEmpty() && sets.isNotEmpty()) return Access(perms, sets, false)
            // Doorman 4.3 and older.
            return Access(emptyList(), listOf(
                Ready("viewer", "Viewer", "Can look, can't change anything", emptySet()),
                Ready("admin", "Admin", "Everything except managing people", setOf("admin"))), true)
        }
    }
}

/** What one person may do: the ready-made sets, and every permission to tick. Without a person ([u]) it invites a new one. */
class AccessPage(a: MainActivity, private val access: Access, private val u: JSONObject?) : SubPage(a) {
    override val title = u?.optString("name") ?: "Invite someone"

    // Someone new starts with nothing but looking.
    private val before = u?.optJSONArray("perms")?.strings().orEmpty().toSet()
    private var on = before

    override suspend fun load() {}

    override fun render(root: LinearLayout) {
        val ready = access.sets.firstOrNull { it.perms == on }
        root.sectionTitle("Ready-made")
        root.card {
            access.sets.forEach { s ->
                row(s.title, s.text, trailing = if (s === ready) "Chosen" else null, icon = R.drawable.ic_m_group) { on = s.perms; a.redraw() }
            }
            if (ready == null) row("Custom", "Just what is on below", trailing = "Chosen", icon = R.drawable.ic_m_tune)
        }
        if (!access.old) {
            root.sectionTitle("Permissions")
            root.card {
                access.perms.forEach { p ->
                    switchRow(p.title, p.text + if (p.strong) "\nFull control of the router: only for someone you trust completely" else "", p.id in on) { yes ->
                        on = if (yes) on + p.id else on - p.id
                        a.redraw()
                    }
                }
            }
            root.note("Everyone can look at devices, WiFi names and the router's health. Inviting and removing people, " +
                "permissions, and removing Doorman stay yours alone.")
        } else root.note("Choosing single permissions: $NEEDS_440")
        root.buttons((if (u == null) "Next: their name" else "Save") to { check { save() } })
    }

    /** Asks once more before someone gets full control. */
    private fun check(then: () -> Unit) {
        val strong = access.perms.filter { it.strong && it.id in on && it.id !in before }
        if (strong.isEmpty()) { then(); return }
        a.confirm("Give full control?", "With ${strong.joinToString(" and ") { "\"${it.title}\"" }} a person can change everything on this router, " +
            "read its passwords, and get around the other permissions. Give it only to someone you trust completely.", "Give it", then)
    }

    private fun JSONObject.access(): JSONObject {
        val ready = access.sets.firstOrNull { it.perms == on }
        put("role", ready?.id ?: "custom")
        return if (ready == null) put("perms", JSONArray(on)) else this
    }

    private fun save() {
        if (u != null) {
            a.act { a.api.post("user_set", JSONObject().put("id", u.optString("id")).access()); a.toast("Saved. It counts at once"); a.closeSub() }
            return
        }
        a.formDialog("Their name", listOf(Triple("Name", "", TEXT)), ok = "Invite") { (name) ->
            if (name.isBlank()) { a.toast("Give a name"); return@formDialog }
            a.act {
                val r = a.api.post("user_add", JSONObject().put("name", name).access())
                a.closeSub()
                showInvite(r)
            }
        }
    }

    private fun showInvite(r: JSONObject) {
        val bmp: Bitmap = BarcodeEncoder().encodeBitmap(r.optString("pair_url"), BarcodeFormat.QR_CODE, 720, 720)
        MaterialAlertDialogBuilder(a)
            .setTitle("Invite ${r.optString("name")}")
            .setMessage("In their Doorman app: Routers → Add a router → Scan QR code.\n" +
                "This QR is their own key to your router; only show it to them.")
            .setView(ImageView(a).apply { setImageBitmap(bmp); setPadding(a.dp(24), a.dp(8), a.dp(24), 0) })
            .setPositiveButton("Done", null)
            .show()
    }
}
