package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

const val NEEDS_4120 = "This needs Doorman 4.12.0 on the router: Router → Check for updates."

/**
 * The web page of a printer, camera or storage box, in the app (router:
 * devpage.uc). At home it opens straight. From away the router passes that one
 * page on over Tailscale, only to this phone, until the page is closed.
 */
object DeviceWeb {
    fun find(a: MainActivity, d: Device) {
        a.toast("Looking for pages of ${d.label}…")
        a.act {
            val r = a.api.get("page_look", "mac=${d.mac}")
            if (r.optString("error") == "unknown action") throw IllegalStateException(NEEDS_4120)
            if (r.has("error")) throw IllegalStateException(r.optString("error"))
            val pages = r.optJSONArray("pages")?.objects().orEmpty()
            a.runOnUiThread { pick(a, d, r.optString("ip"), pages) }
        }
    }

    private fun pick(a: MainActivity, d: Device, ip: String, pages: List<JSONObject>) {
        when (pages.size) {
            0 -> a.info("No page found", "${d.label} is online, but it doesn't answer on any of the usual ports for web pages. Many phones, TVs and bulbs have none.")
            1 -> open(a, d, ip, pages[0])
            else -> MaterialAlertDialogBuilder(a).setTitle("Pages of ${d.label}")
                .setTiles(pages.map { "${name(it)}\nPort ${it.optInt("port")}" + if (it.optBoolean("https")) ", encrypted" else "" }.toTypedArray()) { _, i -> open(a, d, ip, pages[i]) }
                .setNegativeButton("Close", null).show()
        }
    }

    private fun name(p: JSONObject) = p.optString("title").takeIf { !p.isNull("title") && it.isNotEmpty() } ?: when (p.optInt("port")) {
        80, 443 -> "Main page"; 631 -> "Printing (IPP)"; 5000, 5001 -> "Storage box"; 8123 -> "Home Assistant"
        8096 -> "Jellyfin"; 32400 -> "Plex"; 8006 -> "Proxmox"; else -> "Another page"
    }

    private fun open(a: MainActivity, d: Device, ip: String, p: JSONObject) = a.startActivity(Intent(a, RouterActivity::class.java)
        .putExtra(RouterActivity.MODE, RouterActivity.DEVICE).putExtra("mac", d.mac).putExtra("name", d.label)
        .putExtra("ip", ip).putExtra("port", p.optInt("port")).putExtra("https", p.optBoolean("https")))

    /**
     * Is this phone on the WiFi of that router? The router's own code has to
     * come back over the WiFi: another home can have the same addresses.
     */
    fun atHome(c: Context, at: JSONObject): Boolean = try {
        val ip = at.optString("ip")
        val u = URL("http://$ip:${at.optInt("port", 8099)}/cgi-bin/api?a=walk_look&code=${at.optString("code")}")
        (Lan.wifiFor(c, ip)?.openConnection(u) as? HttpURLConnection)?.run {
            connectTimeout = 2000; readTimeout = 4000
            try { responseCode == 200 && JSONObject(inputStream.bufferedReader().use { it.readText() }).optBoolean("ok") } finally { disconnect() }
        } ?: false
    } catch (e: java.io.IOException) { false } catch (e: org.json.JSONException) { false }
}
