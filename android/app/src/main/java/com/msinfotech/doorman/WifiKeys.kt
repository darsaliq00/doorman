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
 * guest WiFi a pass that stops working after some hours.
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
            note(if (guest) "A guest pass is a password for \"${s.optString("ssid").ifEmpty { "your guest WiFi" }}\" that stops working after some hours. Guests scan its QR code and are online, with nothing to type."
                else "Everyone joins \"${s.optString("ssid")}\", each with a password of their own. Take one away and only that person's devices leave; nobody else has to do anything. The usual password keeps working.")
                .setPadding(a.dp(18), a.dp(14), a.dp(18), a.dp(12))
        }
        if (why.isNotEmpty()) { root.card { row("Not possible here", why.replaceFirstChar { it.uppercase() } + ".") }; return }
        if (guest && !s.optBoolean("enabled")) root.card { row("Guest WiFi is off", "Turn it on to make a pass.") }
        else if (change) root.buttons((if (guest) "New guest pass" else "Add person") to { if (guest) newPass(s) else newPerson(s) })

        if (list.isNotEmpty()) {
            root.sectionTitle(if (guest) "Passes that work now" else "People")
            root.card {
                list.forEach { k ->
                    val devs = k.optJSONArray("devices")?.objects().orEmpty().map { it.optString("name") }
                    val left = k.optLong("until") - System.currentTimeMillis() / 1000
                    val sub = listOfNotNull(
                        if (guest) "${formatDuration(left.coerceAtLeast(60))} left" else null,
                        if (devs.isEmpty()) "Not used yet" else "Used by " + devs.joinToString(", "))
                    row(name(k), sub.joinToString(" · "), icon = if (guest) R.drawable.ic_m_timer else R.drawable.ic_m_group,
                        onClick = if (change) ({ pick(k) }) else null)
                }
            }
        }
        if (s.optBoolean("on") && change) {
            root.sectionTitle("Turn off")
            root.card {
                row("Turn off ${if (guest) "guest passes" else "passwords per person"}", "Only the usual password works then. Everyone who used another one leaves.", icon = R.drawable.ic_m_power_settings_new) {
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

    private fun name(k: JSONObject) = k.optString("name").ifEmpty { "Guest pass" }

    private fun newPerson(s: JSONObject) = a.formDialog("Add person", listOf(
        Triple("Name, for example Sara", "", TEXT), Triple("Password (optional)", "", PASSWORD),
    ), ok = "Add", message = listOfNotNull("Without a password the router makes one up.", if (s.optBoolean("on")) null else first(s)).joinToString(" ")) { (name, key) ->
        if (name.isBlank()) { a.toast("Give a name"); return@formDialog }
        add(JSONObject().put("net", net).put("name", name).apply { if (key.isNotEmpty()) put("key", key) })
    }

    private fun first(s: JSONObject) = "WiFi restarts for a few seconds" + (if (s.optBoolean("wpa3")) " and changes from WPA3 to WPA2, which more than one password needs." else ".")

    private fun newPass(s: JSONObject) {
        val hours = listOf(2, 4, 12, 24, 72, 168)
        MaterialAlertDialogBuilder(a).setTitle("How long does it work?")
            .setTiles(arrayOf("2 hours", "4 hours", "12 hours", "1 day", "3 days", "1 week")) { _, i ->
                a.formDialog("New guest pass", listOf(Triple("For whom? (optional)", "", TEXT)), ok = "Make pass", message = if (s.optBoolean("on")) null else first(s)) { (name) ->
                    add(JSONObject().put("net", net).put("name", name).put("hours", hours[i]))
                }
            }.setNegativeButton("Cancel", null).show()
    }

    private fun add(body: JSONObject) = a.act {
        val r = a.api.change("wifikey_add", body)
        qr(r)
        if (!guest) WifiCopy.after(a)
    }

    private fun qr(k: JSONObject) = WifiQr.show(a, name(k), "Scan with a phone camera to join \"${k.optString("ssid")}\"." +
        (if (guest) "\nWorks until ${until(k.optLong("until"))}." else "") + "\nPassword: ${k.optString("key")}",
        WifiQr.text(k.optString("ssid"), k.optString("key"), "psk2", false))

    private fun until(t: Long) = android.text.format.DateUtils.formatDateTime(a, t * 1000,
        android.text.format.DateUtils.FORMAT_SHOW_TIME or android.text.format.DateUtils.FORMAT_SHOW_DATE or android.text.format.DateUtils.FORMAT_ABBREV_ALL)

    private fun pick(k: JSONObject) {
        MaterialAlertDialogBuilder(a).setTitle(name(k))
            .setTiles(arrayOf("Show QR code\nAnd the password", if (guest) "Remove\nIts devices leave the guest WiFi now" else "Remove\nThe devices that used this password leave the WiFi now")) { _, i ->
                if (i == 0) a.act {
                    val all = a.api.get("wifikeys", "reveal=1").optJSONObject(net) ?: JSONObject()
                    val full = all.optJSONArray("list")?.objects().orEmpty().firstOrNull { it.optString("id") == k.optString("id") } ?: throw Exception("this password is gone")
                    qr(full.put("ssid", all.optString("ssid")))
                } else a.confirm("Remove ${name(k)}?", "This password stops working" + (if (guest) "." else ". Everyone else stays connected."), "Remove") {
                    a.act("Removed") {
                        a.api.post("wifikey_del", JSONObject().put("id", k.optString("id")))
                        if (!guest) WifiCopy.after(a)
                    }
                }
            }.setNegativeButton("Cancel", null).show()
    }

    companion object {
        const val PEOPLE = "Passwords per person"
        const val PASSES = "Guest passes"
    }
}
