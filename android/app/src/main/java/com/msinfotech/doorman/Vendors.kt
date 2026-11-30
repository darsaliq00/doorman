package com.msinfotech.doorman

import android.content.Context

/**
 * Device maker from the MAC address (first three bytes), using a compact copy
 * of Wireshark's manufacturer list in assets/oui.tsv. Phones that use a
 * random MAC per network have the "locally administered" bit set; those show
 * as "Private address".
 */
object Vendors {
    @Volatile private var table: Map<String, String>? = null

    fun of(context: Context, mac: String): String? {
        val clean = mac.replace(":", "").uppercase()
        if (clean.length < 6) return null
        val first = clean.substring(0, 2).toIntOrNull(16) ?: return null
        if (first and 0x02 != 0) return "Private address"
        return load(context)[clean.substring(0, 6)]
    }

    private fun load(context: Context): Map<String, String> = table ?: synchronized(this) {
        table ?: context.assets.open("oui.tsv").bufferedReader().useLines { lines ->
            lines.mapNotNull { l ->
                val i = l.indexOf('\t')
                if (i == 6) l.substring(0, 6) to l.substring(7) else null
            }.toMap(HashMap(48_000))
        }.also { table = it }
    }
}
