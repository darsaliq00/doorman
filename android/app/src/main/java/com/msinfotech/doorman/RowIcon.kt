package com.msinfotech.doorman

/** The icon and colour of a menu row or choice, found by how its title starts. */
enum class RowIcon(val drawable: Int, val color: Int, vararg val titles: String) {
    INTERFACES(R.drawable.ic_m_settings_ethernet, R.color.i_teal, "Interfaces", "Add VLAN"),
    NETWORKS(R.drawable.ic_m_lan, R.color.i_violet, "Networks"),
    INTERNET(R.drawable.ic_m_public, R.color.i_blue, "Internet connection"),
    VPN(R.drawable.ic_m_vpn_lock, R.color.i_green, "VPN", "Internet through"),
    SETUP(R.drawable.ic_m_auto_fix_high, R.color.i_orange, "Quick setup"),
    ADDRESS(R.drawable.ic_m_router, R.color.i_blue, "Router address", "Routers"),
    DHCP(R.drawable.ic_m_dns, R.color.i_violet, "DHCP server"),
    POOL(R.drawable.ic_m_format_list_numbered, R.color.i_teal, "Addresses given out"),
    FIRMWARE(R.drawable.ic_m_system_update, R.color.i_green, "Check for updates", "Update available", "Upgrade tool missing"),
    SAVE(R.drawable.ic_m_save, R.color.i_blue, "Save settings"),
    RESTORE(R.drawable.ic_m_restore, R.color.i_orange, "Restore settings"),
    PING(R.drawable.ic_m_network_ping, R.color.i_teal, "Ping"),
    TRACE(R.drawable.ic_m_route, R.color.i_violet, "Traceroute"),
    SPEED(R.drawable.ic_m_speed, R.color.i_orange, "Speed test", "Change SQM speeds", "SQM is installed"),
    PEOPLE(R.drawable.ic_m_group, R.color.i_blue, "People"),
    SCHEDULES(R.drawable.ic_m_event, R.color.i_violet, "Schedules"),
    LOG(R.drawable.ic_m_history, R.color.i_teal, "Activity log"),
    BACKGROUND(R.drawable.ic_m_notifications_active, R.color.i_orange, "Background alerts"),
    ALERTS(R.drawable.ic_m_notifications, R.color.i_orange, "Alerts"),
    CHECK(R.drawable.ic_m_health_and_safety, R.color.i_green, "Router check"),
    TERMINAL(R.drawable.ic_m_terminal, R.color.i_violet, "Terminal"),
    LUCI(R.drawable.ic_m_tune, R.color.i_teal, "Router settings"),
    LOCK(R.drawable.ic_m_lock, R.color.i_green, "App lock"),
    SETTINGS(R.drawable.ic_m_settings, R.color.i_blue, "App settings"),
    SUPPORT(R.drawable.ic_m_favorite, R.color.i_red, "Support Doorman"),
    INSTALL(R.drawable.ic_m_install_mobile, R.color.i_blue, "Install router package"),
    DIAGNOSTICS(R.drawable.ic_m_bug_report, R.color.i_orange, "Send diagnostics"),
    ABOUT(R.drawable.ic_m_info, R.color.i_blue, "About Doorman", "What's new"),
    REMOVE(R.drawable.ic_m_delete, R.color.i_red, "Remove", "Forget", "Delete"),
    WIFI(R.drawable.ic_wifi, R.color.i_blue, "WiFi doctor", "Guest WiFi"),
    PASSWORD(R.drawable.ic_m_wifi_password, R.color.i_green, "Change password", "Name, password and timer"),
    CHANNEL(R.drawable.ic_m_tune, R.color.i_teal, "Channel"),
    RESTART(R.drawable.ic_refresh, R.color.i_orange, "Restart WiFi"),
    LIGHT(R.drawable.ic_m_lightbulb, R.color.i_orange, "Lights"),
    MAC_FILTER(R.drawable.ic_shield, R.color.i_blue, "MAC filter"),
    APPROVE(R.drawable.ic_m_check_circle, R.color.i_green, "Approve", "Resume internet"),
    BLOCK(R.drawable.ic_m_block, R.color.i_red, "Block", "Kill switch"),
    PAUSE(R.drawable.ic_m_pause, R.color.i_orange, "Pause internet"),
    BEDTIME(R.drawable.ic_m_bedtime, R.color.i_violet, "Bedtime", "Change bedtime"),
    MONTH(R.drawable.ic_m_data_usage, R.color.i_teal, "Monthly data limit", "Data limit:"),
    DAY(R.drawable.ic_m_today, R.color.i_teal, "Daily"),
    POWER(R.drawable.ic_m_power_settings_new, R.color.i_green, "Wake up", "Turn off", "Turn on", "On"),
    PIN(R.drawable.ic_m_push_pin, R.color.i_blue, "Always give it"),
    EDIT(R.drawable.ic_m_edit, R.color.i_blue, "Rename", "Edit", "Change name"),
    HIDDEN(R.drawable.ic_m_visibility_off, R.color.i_violet, "Hidden"),
    FILE(R.drawable.ic_m_description, R.color.i_blue, "Pick the .conf"),
    QR(R.drawable.ic_m_qr_code_scanner, R.color.i_violet, "Scan its QR"),
    PASTE(R.drawable.ic_m_content_paste, R.color.i_teal, "Paste the config"),
    LICENSE(R.drawable.ic_m_code, R.color.i_violet, "License:", "Open-source licenses");

    companion object {
        fun of(title: String): RowIcon? = entries.firstOrNull { e -> e.titles.any { if (it == "On") title == it else title.startsWith(it) } }
        fun colorOf(drawable: Int): Int = entries.firstOrNull { it.drawable == drawable }?.color ?: R.color.i_blue
    }
}
