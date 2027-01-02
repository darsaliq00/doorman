package com.msinfotech.doorman

import android.widget.ImageView
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import org.json.JSONObject

/** The QR code phones join a WiFi with. */
object WifiQr {
    private fun esc(s: String) = s.replace(Regex("([\\\\;,:\"])"), "\\\\$1")

    fun text(ssid: String, key: String, encryption: String, hidden: Boolean): String {
        val t = if (encryption == "none") "nopass" else if (encryption.startsWith("sae") && !encryption.contains("mixed")) "SAE" else "WPA"
        return "WIFI:T:$t;S:${esc(ssid)};P:${esc(key)};H:$hidden;;"
    }

    fun show(a: MainActivity, title: String, message: String, code: String) = a.runOnUiThread {
        MaterialAlertDialogBuilder(a).setTitle(title).setMessage(message)
            .setView(ImageView(a).apply {
                setImageBitmap(BarcodeEncoder().encodeBitmap(code, BarcodeFormat.QR_CODE, 720, 720))
                contentDescription = "QR code"
                setPadding(a.dp(24), a.dp(8), a.dp(24), 0)
            })
            .setPositiveButton("Done", null).show()
    }
}

/**
 * More than one password on one WiFi (router: wifikeys.uc). At home one per
 * person, so one can be taken away without a new password for everyone. On the
 * guest WiFi a visitor card: a password that stops working after some hours,
 * and shows when the visitor came and left.
 */
class WifiKeysPage(a: MainActivity, private val guest: Boolean) : SubPage(a) {
    override val title = if (guest) PASSES else PEOPLE
    private val net = if (guest) "guest" else "home"
    private var data: JSONObject? = null
    private val change get() = a.can(if (guest) "guest" else "wifi")

    override suspend fun load() { data = a.api.get("wifikeys") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        val d = data ?: run { if (error == null) root.card { row("Loading…") }; return }
        if (d.has("error")) { root.card { row("Update the router first", NEEDS_480) }; return }
        val s = d.optJSONObject(net) ?: JSONObject()
        val why = s.optString("why")
        val list = s.optJSONArray("list")?.objects().orEmpty().sortedBy { if (guest) it.optLong("until") else it.optLong("made") }
        root.card {
            note(if (guest) "A card for one visitor, for \"${s.optString("ssid").ifEmpty { "your guest WiFi" }}\". They scan its QR code and are online, with nothing to type. It stops by itself" + if (s.optBoolean("from_first")) ", and you see when they came and left." else "."
                else "Everyone joins \"${s.optString("ssid")}\", each with a password of their own. Take one away and only that person's devices leave; nobody else has to do anything. The usual password keeps working.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
        }
        if (guest && why.startsWith("set up guest WiFi")) {
            root.card { row("You have no guest WiFi yet", "Visitor cards are for the guest WiFi: a separate network, internet only.") }
            if (change) root.buttons("Set up guest WiFi" to { WifiPage(a).setupGuest(null) })
            return
        }
        if (why.isNotEmpty()) { root.card { row("Not possible here", why.replaceFirstChar { it.uppercase() } + ".") }; return }
        if (guest && !s.optBoolean("enabled")) root.card { row("Guest WiFi is off", "Turn it on to make a card.") }
        else if (change) root.buttons((if (guest) "New visitor card" else "Add person") to { if (guest) newPass(s) else newPerson(s) })

        if (list.isNotEmpty()) {
            root.sectionTitle(if (guest) "Cards that work now" else "People")
            root.card {
                list.forEach { k ->
                    val devs = k.optJSONArray("devices")?.objects().orEmpty().map { it.optString("name") }
                    val left = k.optLong("until") - System.currentTimeMillis() / 1000
                    val hours = k.optInt("hours"); val came = k.optLong("came")
                    val sub = listOfNotNull(
                        if (!guest) null else if (k.optBoolean("here")) "Here since ${at(came)}" else if (came > 0) "Came ${at(came)}, last here ${at(k.optLong("seen"))}" else null,
                        if (!guest) null else if (hours > 0) "Works for ${long(hours)} from when they join" else "${formatDuration(left.coerceAtLeast(60))} left",
                        k.optString("band").takeIf { it.isNotEmpty() }?.let { "Only ${WifiCopy.band(it)}" },
                        if (devs.isNotEmpty()) "Used by " + devs.joinToString(", ") else if (came > 0) null else "Not used yet")
                    row(name(k), sub.joinToString(" · "), icon = if (guest) (if (k.optBoolean("here")) R.drawable.ic_m_check_circle else R.drawable.ic_m_timer) else R.drawable.ic_m_group,
                        onClick = if (change) ({ pick(k) }) else null)
                }
            }
        }
        val past = s.optJSONArray("past")?.objects().orEmpty()
        if (guest && past.isNotEmpty()) {
            root.sectionTitle("Earlier visitors")
            root.card {
                past.take(30).forEach { v ->
                    val devs = v.optJSONArray("devices")?.strings().orEmpty()
                    row(name(v), "${at(v.optLong("came"))} to ${at(v.optLong("left"))}" + if (devs.isEmpty()) "" else " · " + devs.joinToString(", "), icon = R.drawable.ic_m_history)
                }
                buttons("Clear this list" to { a.confirm("Clear the earlier visitors?", "The router forgets who came and when. Cards that work now stay.", "Clear") { a.act("Cleared") { a.api.post("visits_clear") } } }, outlined = true)
            }
            root.note("Kept on the router for 30 days. Only the owner sees it, and people who may look after the guest WiFi.")
        }
        if (s.optBoolean("on") && change) {
            root.sectionTitle("Turn off")
            root.card {
                row("Turn off ${if (guest) "visitor cards" else "passwords per person"}", "Only the usual password works then. Everyone who used another one leaves.", icon = R.drawable.ic_m_power_settings_new) {
                    a.confirm("Turn off?", (if (list.isEmpty()) "" else "${list.size} password${if (list.size == 1) "" else "s"} stop working. ") + "WiFi restarts for a few seconds.", "Turn off") {
                        a.act("Turned off") {
                            a.api.change("wifikeys_set", JSONObject().put("net", net).put("on", false))
                            if (!guest) WifiCopy.after(a)
                        }
                    }
                }
            }
        }
        root.card { note(if (s.optBoolean("on")) "This WiFi uses WPA2 while this is on: WPA3 allows only one password." +
                if (guest) "" else " On a 6 GHz network, which is WPA3 only, just the usual password works."
            else (if (s.optBoolean("wpa3")) "The first one changes this WiFi from WPA3 to WPA2, because WPA3 allows only one password. " else "") +
                "WiFi restarts for a few seconds at the first one, and not for the ones after it.").setPadding(a.dp(18), a.dp(12), a.dp(18), a.dp(12)) }
    }

    private fun name(k: JSONObject) = k.optString("name").ifEmpty { "Visitor" }

    /** The bands a password can be for: none to choose from with one band, or a router before 4.13.0. */
    private fun bands(s: JSONObject) = s.optJSONArray("bands")?.objects().orEmpty().distinctBy { it.optString("band") }.takeIf { it.size > 1 }.orEmpty()

    /** Asks which WiFi a password works on, and hands over its band: "" for all. */
    private fun which(s: JSONObject, now: String?, then: (String) -> Unit) {
        val l = bands(s); if (l.isEmpty()) { then(""); return }
        val ids = listOf("") + l.map { it.optString("band") }
        fun mark(b: String) = if (b == now) " (now)" else ""
        MaterialAlertDialogBuilder(a).setTitle("Which WiFi does it work on?")
            .setTiles((listOf("All of them${mark("")}\nThe phone picks the best one") + l.map { b ->
                "Only ${WifiCopy.band(b.optString("band"))}${mark(b.optString("band"))}\n${b.optString("ssid")}" + if (b.optBoolean("enabled")) "" else ", off now" }).toTypedArray()) { _, i ->
                // One name for several bands: a phone can't tell them apart before it tries.
                if (i > 0 && l.any { it !== l[i - 1] && it.optString("ssid") == l[i - 1].optString("ssid") })
                    a.confirm("Both have the same name", "A phone sees one WiFi called \"${l[i - 1].optString("ssid")}\". It can try the other band first and say that the password is wrong. Give the bands different names to avoid that.", "Use it anyway") { then(ids[i]) }
                else then(ids[i])
            }.setNegativeButton("Cancel", null).show()
    }

    private fun newPerson(s: JSONObject) = which(s, null) { band -> newPerson(s, band) }

    private fun newPerson(s: JSONObject, band: String) = a.formDialog("Add person", listOf(
        Triple("Name, for example Sara", "", TEXT), Triple("Password (optional)", "", PASSWORD),
    ), ok = "Add", message = listOfNotNull("Without a password the router makes one up.", if (s.optBoolean("on")) null else first(s)).joinToString(" ")) { (name, key) ->
        if (name.isBlank()) { a.toast("Give a name"); return@formDialog }
        add(JSONObject().put("net", net).put("name", name).apply { if (key.isNotEmpty()) put("key", key); if (band.isNotEmpty()) put("band", band) })
    }

    private fun first(s: JSONObject) = "WiFi restarts for a few seconds" + (if (s.optBoolean("wpa3")) " and changes from WPA3 to WPA2, which more than one password needs." else ".")

    private fun newPass(s: JSONObject) {
        val hours = listOf(2, 4, 12, 24, 72, 168)
        fun who(h: Int, later: Boolean) = a.formDialog("New visitor card", listOf(Triple("For whom? For example Anna", "", TEXT)), ok = "Make card", message = if (s.optBoolean("on")) null else first(s)) { (name) ->
            add(JSONObject().put("net", net).put("name", name).put("hours", h).put("from_first", later))
        }
        MaterialAlertDialogBuilder(a).setTitle("How long does it work?")
            .setTiles(hours.map { long(it) }.toTypedArray()) { _, i ->
                if (!s.optBoolean("from_first")) who(hours[i], false)
                else MaterialAlertDialogBuilder(a).setTitle("${long(hours[i])}, from when?")
                    .setTiles(arrayOf("From now", "From when they join\nFor a card you send before the visit")) { _, w -> who(hours[i], w == 1) }
                    .setNegativeButton("Cancel", null).show()
            }.setNegativeButton("Cancel", null).show()
    }

    private fun long(h: Int) = when { h == 168 -> "1 week"; h == 24 -> "1 day"; h % 24 == 0 -> "${h / 24} days"; h == 1 -> "1 hour"; else -> "$h hours" }

    /** The time, with the day unless it is today. */
    private fun at(t: Long) = if (android.text.format.DateUtils.isToday(t * 1000)) OutagesPage.hm(t) else until(t)

    private fun add(body: JSONObject) = a.act {
        val r = a.api.change("wifikey_add", body)
        qr(r)
        if (!guest) WifiCopy.after(a)
    }

    private fun qr(k: JSONObject) = if (guest) card(k) else WifiQr.show(a, name(k), "Scan with a phone camera to join \"${k.optString("ssid")}\"." +
        "\nPassword: ${k.optString("key")}",
        WifiQr.text(k.optString("ssid"), k.optString("key"), "psk2", false))

    /** The card to show on this phone or to send. */
    private fun card(k: JSONObject) = a.runOnUiThread {
        val works = if (k.optInt("hours") > 0) "Works for ${long(k.optInt("hours"))}, from when you join" else "Works until ${until(k.optLong("until"))}"
        val b = VisitorCard.draw(k.optString("name"), k.optString("ssid"), k.optString("key"), works)
        MaterialAlertDialogBuilder(a).setView(ImageView(a).apply {
            setImageBitmap(b); adjustViewBounds = true; contentDescription = "Visitor card with a QR code"
            setPadding(a.dp(16), a.dp(16), a.dp(16), 0)
        }).setPositiveButton("Send") { _, _ ->
            a.act {
                val f = java.io.File(a.cacheDir, "reports").apply { mkdirs() }.resolve("visitor-card.png")
                f.outputStream().use { b.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
                a.runOnUiThread { a.sharePicture(f, "WiFi for ${name(k)}") }
            }
        }.setNegativeButton("Done", null).show()
    }

    private fun until(t: Long) = android.text.format.DateUtils.formatDateTime(a, t * 1000,
        android.text.format.DateUtils.FORMAT_SHOW_TIME or android.text.format.DateUtils.FORMAT_SHOW_DATE or android.text.format.DateUtils.FORMAT_ABBREV_ALL)

    private fun pick(k: JSONObject) {
        val s = data?.optJSONObject(net) ?: JSONObject()
        val band = if (guest || bands(s).isEmpty()) null else k.optString("band")
        MaterialAlertDialogBuilder(a).setTitle(name(k))
            .setTiles(listOfNotNull(if (guest) "Show or send the card\nWith the QR code" else "Show QR code\nAnd the password", if (guest) "Remove\nIts devices leave the guest WiFi now" else "Remove\nThe devices that used this password leave the WiFi now",
                band?.let { "Which WiFi it works on\nNow: ${if (it.isEmpty()) "all of them" else "only ${WifiCopy.band(it)}"}" }).toTypedArray()) { _, i ->
                if (i == 2) which(s, band) { b ->
                    a.act("Saved") {
                        a.api.post("wifikey_set", JSONObject().put("id", k.optString("id")).put("band", b))
                        WifiCopy.after(a)
                    }
                } else if (i == 0) a.act {
                    val all = a.api.get("wifikeys", "reveal=1").optJSONObject(net) ?: JSONObject()
                    val full = all.optJSONArray("list")?.objects().orEmpty().firstOrNull { it.optString("id") == k.optString("id") } ?: throw Exception("this password is gone")
                    qr(full.put("ssid", full.optString("ssid").ifEmpty { all.optString("ssid") }))
                } else a.confirm("Remove ${name(k)}?", (if (guest) "This card" else "This password") + " stops working" + (if (guest) "." else ". Everyone else stays connected."), "Remove") {
                    a.act("Removed") {
                        a.api.post("wifikey_del", JSONObject().put("id", k.optString("id")))
                        if (!guest) WifiCopy.after(a)
                    }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    companion object {
        const val PEOPLE = "Passwords per person"
        const val PASSES = "Visitor cards"
    }
}

/** A visitor card as a picture: always dark on white, so every camera reads the code. */
object VisitorCard {
    private const val W = 1080
    private const val INK = 0xFF16202E.toInt()
    private const val SOFT = 0xFF5B6675.toInt()

    fun draw(name: String, ssid: String, key: String, works: String): android.graphics.Bitmap {
        val h = 1500; val b = android.graphics.Bitmap.createBitmap(W, h, android.graphics.Bitmap.Config.ARGB_8888); val c = android.graphics.Canvas(b)
        val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { textAlign = android.graphics.Paint.Align.CENTER }
        fun line(text: String, y: Float, size: Float, color: Int = INK, bold: Boolean = false) {
            p.color = color; p.textSize = size; p.typeface = if (bold) android.graphics.Typeface.DEFAULT_BOLD else android.graphics.Typeface.DEFAULT
            // Long names get smaller instead of running off the card.
            val wide = p.measureText(text); if (wide > W - 120) p.textSize = size * (W - 120) / wide
            c.drawText(text, W / 2f, y, p)
        }
        c.drawColor(android.graphics.Color.WHITE)
        p.color = 0xFF1F6FD0.toInt(); c.drawRect(0f, 0f, W.toFloat(), 26f, p)
        line(if (name.isEmpty()) "Welcome" else "Welcome, $name", 150f, 76f, bold = true)
        line("Point your camera at the code to join the WiFi", 222f, 38f, SOFT)
        val qr = BarcodeEncoder().encodeBitmap(WifiQr.text(ssid, key, "psk2", false), BarcodeFormat.QR_CODE, 800, 800)
        c.drawBitmap(qr, (W - 800) / 2f, 250f, null)
        line("WiFi", 1112f, 34f, SOFT); line(ssid, 1172f, 54f, bold = true)
        line("Password", 1246f, 34f, SOFT); line(key, 1306f, 54f, bold = true)
        line(works, 1420f, 38f, SOFT)
        return b
    }
}
