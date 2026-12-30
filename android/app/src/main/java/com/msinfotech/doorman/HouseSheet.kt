package com.msinfotech.doorman

import android.content.Context
import android.graphics.Bitmap
import android.print.PrintAttributes
import android.print.PrintManager
import android.text.TextUtils
import android.util.Base64
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/** One page to print and hang up: the WiFi with its QR code, and what to do when the internet is down. */
class HouseSheetPage(a: MainActivity) : SubPage(a) {
    override val title = "House sheet"
    private val id = Prefs(a).current?.id ?: ""
    private var texts = try { JSONObject(Prefs(a).sheet(id)) } catch (e: Exception) { JSONObject() }
    private var nets: List<JSONObject> = emptyList()
    private var web: WebView? = null            // kept while it prints

    override suspend fun load() {
        val w = a.api.get("wifi")
        nets = w.optJSONObject("guest")?.takeIf { it.optBoolean("exists") }?.optJSONArray("networks")?.objects().orEmpty().map { it.put("guest", true) } +
            w.optJSONArray("networks")?.objects().orEmpty().filter { !it.optBoolean("guest") }
        nets = nets.distinctBy { it.optString("ssid") }
    }

    /** The WiFi on the sheet: the one that was picked, else the guest WiFi. The home WiFi only if somebody picks it. */
    private val net get() = if (texts.optString("wifi") == NONE) null
        else nets.firstOrNull { it.optString("ssid") == texts.optString("wifi") } ?: nets.firstOrNull { it.optBoolean("guest") }

    override fun render(root: LinearLayout) {
        errorCard(root)
        root.note("One page to print and hang up, for guests, grandparents and babysitters: the WiFi with a QR code, and what to do when the internet is down. The texts stay on this phone.")
        root.sectionTitle("On the sheet")
        root.card {
            val may = a.can("wifi", "guest")
            row("WiFi", net?.let { it.optString("ssid") + if (it.optBoolean("guest")) " (guest WiFi)" else " (home WiFi)" } ?: "None", icon = R.drawable.ic_wifi, onClick = if (may) ({ pick() }) else null)
            FIELDS.forEach { f -> row(f.title, texts.optString(f.key).ifEmpty { f.hint }, icon = f.icon) { edit(f) } }
        }
        root.card { buttons("Print or save as PDF" to { print() }) }
        if (net?.optBoolean("guest") == false) root.note("This is your home WiFi: everyone who sees the sheet can join your home network. A guest WiFi is safer.")
    }

    private fun save(key: String, v: String) { texts.put(key, v); Prefs(a).setSheet(id, texts.toString()); a.redraw() }

    private fun pick() {
        val labels = nets.map { it.optString("ssid") + "\n" + if (it.optBoolean("guest")) "Guest WiFi: internet only" else "Home WiFi" } + "No WiFi on the sheet"
        MaterialAlertDialogBuilder(a).setTitle("Which WiFi?").setTiles(labels.toTypedArray()) { _, i -> save("wifi", nets.getOrNull(i)?.optString("ssid") ?: NONE) }
            .setNegativeButton("Cancel", null).show()
    }

    private fun edit(f: Field) = a.formDialog(f.title, listOf(Triple(f.hint, texts.optString(f.key), TEXT))) { (t) -> save(f.key, t.trim().take(200)) }

    private fun print() = a.act {
        val n = net; var wifi: Triple<String, String, String>? = null
        if (n != null && a.can("wifi", "guest")) {
            val full = a.api.get("wifi", "reveal=1")
            val all = full.optJSONArray("networks")?.objects().orEmpty() + full.optJSONObject("guest")?.optJSONArray("networks")?.objects().orEmpty()
            all.firstOrNull { it.optString("id") == n.optString("id") }?.let { x ->
                wifi = Triple(x.optString("ssid"), x.optString("key"), WifiQr.text(x.optString("ssid"), x.optString("key"), x.optString("encryption"), x.optBoolean("hidden")))
            } ?: throw IllegalStateException("this WiFi is gone: pick another one")
        }
        val name = Prefs(a).current?.name ?: "Home"
        val page = html(name, wifi, wifi?.let { qr(it.third) }) { texts.optString(it) }
        a.runOnUiThread {
            val v = WebView(a); web = v
            v.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView, url: String) {
                    val m = a.getSystemService(Context.PRINT_SERVICE) as PrintManager
                    m.print("House sheet $name", view.createPrintDocumentAdapter("House sheet $name"), PrintAttributes.Builder().build())
                }
            }
            v.loadDataWithBaseURL(null, page, "text/html", "UTF-8", null)
        }
    }

    class Field(val key: String, val title: String, val hint: String, val icon: Int)

    companion object {
        private const val NONE = "\u0000none"
        val FIELDS = listOf(
            Field("router", "Where the router is", "For example: hall, white box on the shelf", R.drawable.ic_router),
            Field("plug", "Which plug it is", "For example: the one with the blue tape", R.drawable.ic_m_power_settings_new),
            Field("modem", "Modem of the provider", "For example: black box next to it (empty = none)", R.drawable.ic_m_router),
            Field("provider", "Provider and phone number", "Who to call when it stays down", R.drawable.ic_m_public),
            Field("me", "Your phone number", "For questions", R.drawable.ic_m_group),
            Field("more", "Anything else", "For example: TV remote, heating, bins on Tuesday", R.drawable.ic_m_edit),
        )

        private fun qr(text: String): String {
            val out = ByteArrayOutputStream()
            BarcodeEncoder().encodeBitmap(text, BarcodeFormat.QR_CODE, 900, 900).compress(Bitmap.CompressFormat.PNG, 100, out)
            return Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        }

        /** [wifi]: name, password, QR text. Everything a person typed is escaped. */
        fun html(name: String, wifi: Triple<String, String, String>?, qr: String?, text: (String) -> String): String {
            fun e(s: String) = TextUtils.htmlEncode(s)
            val router = text("router"); val plug = text("plug"); val modem = text("modem"); val provider = text("provider")
            val steps = buildList {
                add("Look whether other phones have the same problem. If not, turn WiFi off and on again on yours.")
                add("Pull the plug of the router" + (if (router.isNotEmpty()) " (${e(router)})" else "") + (if (plug.isNotEmpty()) ". The plug: ${e(plug)}" else "") + "." +
                    if (modem.isNotEmpty()) " Also the modem: ${e(modem)}." else "")
                add("Wait 10 seconds" + (if (modem.isNotEmpty()) ", plug in the modem, wait 2 minutes, then plug in the router." else ", then plug it in again."))
                add("Wait 3 minutes. Don't press the small reset button: it deletes all settings.")
                if (provider.isNotEmpty()) add("Still nothing? Call ${e(provider)}.")
            }
            return """<!DOCTYPE html><html><head><meta charset="utf-8"><style>
                @page { margin: 14mm } body { font-family: sans-serif; color: #111; font-size: 13pt; line-height: 1.45; margin: 0 }
                h1 { font-size: 24pt; margin: 0 0 6mm } h2 { font-size: 16pt; margin: 8mm 0 3mm; border-bottom: 1px solid #999; padding-bottom: 1mm }
                table { width: 100%; border-collapse: collapse } td { vertical-align: middle; padding: 0 } img { width: 58mm; height: 58mm; display: block }
                .big { font-size: 19pt; font-weight: bold; word-break: break-all } .small { color: #444; font-size: 11pt } li { margin-bottom: 2mm }
                </style></head><body><h1>${e(name)}</h1>""" +
                (if (wifi != null && qr != null) """<h2>WiFi</h2><table><tr><td style="width:64mm"><img src="data:image/png;base64,$qr"></td><td>
                    <div class="small">Name</div><div class="big">${e(wifi.first)}</div>""" +
                    (if (wifi.second.isNotEmpty()) """<div class="small" style="margin-top:4mm">Password</div><div class="big">${e(wifi.second)}</div>""" else "") +
                    """<div class="small" style="margin-top:4mm">Point the phone's camera at the square and tap the message.</div></td></tr></table>""" else "") +
                "<h2>No internet?</h2><ol>" + steps.joinToString("") { "<li>$it</li>" } + "</ol>" +
                (if (text("me").isNotEmpty() || text("more").isNotEmpty()) "<h2>Good to know</h2>" else "") +
                (if (text("me").isNotEmpty()) "<p>Questions? Call ${e(text("me"))}.</p>" else "") +
                (if (text("more").isNotEmpty()) "<p>${e(text("more"))}</p>" else "") + "</body></html>"
        }
    }
}
