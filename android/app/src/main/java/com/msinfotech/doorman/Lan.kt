package com.msinfotech.doorman

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.net.Inet4Address
import java.net.InetAddress

/**
 * Reaching a router at home when its WiFi has no internet. Android then sends
 * everything over mobile data, where 192.168.x.x leads nowhere, so requests to
 * the router have to ask for the WiFi network by name.
 */
object Lan {
    private fun cm(c: Context) = c.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    private fun isHome(cap: NetworkCapabilities?) = cap != null && !cap.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
        (cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || cap.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))

    /** The WiFi (or Ethernet) network the phone is on, with or without internet. */
    @Suppress("DEPRECATION")
    private fun homeNetworks(c: Context): List<Network> = cm(c).allNetworks.filter { isHome(cm(c).getNetworkCapabilities(it)) }

    /** The router of that network: almost always the one to set up. */
    fun gateway(c: Context): String? = try {
        homeNetworks(c).firstNotNullOfOrNull { n ->
            cm(c).getLinkProperties(n)?.routes?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
        }
    } catch (e: Exception) { null }

    /** The WiFi this phone is on, if [host] is on it. Never mobile data or a VPN: for measuring the WiFi itself. */
    @Suppress("DEPRECATION")
    fun wifiFor(c: Context, host: String): Network? = try {
        val ip = InetAddress.getByName(host)
        cm(c).allNetworks.firstOrNull { n ->
            val cap = cm(c).getNetworkCapabilities(n)
            cap != null && cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !cap.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                cm(c).getLinkProperties(n)?.routes.orEmpty().any { !it.isDefaultRoute && it.matches(ip) }
        }
    } catch (e: Exception) { null }

    /**
     * The network to use for [host], or null for the phone's normal choice.
     * Only for addresses on the WiFi the phone is on, while mobile data (or
     * nothing) is the default. A VPN that is on keeps deciding for itself.
     */
    fun networkFor(c: Context, host: String?): Network? = try {
        val active = cm(c).getNetworkCapabilities(cm(c).activeNetwork)
        if (host == null || !host.matches(Regex("[0-9.]+")) || isHome(active) ||
            active?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) null
        else InetAddress.getByName(host).let { ip ->
            homeNetworks(c).firstOrNull { n ->
                cm(c).getLinkProperties(n)?.routes.orEmpty().any { !it.isDefaultRoute && it.matches(ip) }
            }
        }
    } catch (e: Exception) { null }
}
