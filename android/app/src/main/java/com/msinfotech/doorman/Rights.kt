package com.msinfotech.doorman

import org.json.JSONObject

/**
 * What the person using this app may do on a router, from the router's
 * "whoami". The router checks every change itself; this only decides what to
 * show. The permissions are listed in router/doorman/users.uc.
 */
class Rights(private val role: String, private val perms: Set<String>) {
    /** The one who manages people. May do everything. */
    val owner get() = role == "owner"

    /** Can only look. */
    val none get() = !owner && perms.isEmpty()

    /** Any one of these permissions is enough. */
    fun can(vararg any: String) = owner || any.any { it in perms }

    companion object {
        val OWNER = Rights("owner", emptySet())

        /** A router with Doorman 4.3 or older knows only owner, admin and viewer. */
        private val OLD_ADMIN = setOf("devices", "limits", "guest", "tests", "wifi", "restart", "adblock", "internet",
            "logs", "software", "system", "terminal")

        fun of(whoami: JSONObject): Rights {
            val role = whoami.optString("role").ifEmpty { "owner" }
            val perms = whoami.optJSONArray("perms")?.strings()?.toSet()
            return Rights(role, perms ?: if (role == "admin") OLD_ADMIN else emptySet())
        }

        suspend fun ask(api: Api) = of(api.get("whoami"))
    }
}
