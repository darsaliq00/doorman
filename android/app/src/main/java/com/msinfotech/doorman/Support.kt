package com.msinfotech.doorman

import android.content.Context
import android.content.Intent
import android.net.Uri
import com.google.android.material.dialog.MaterialAlertDialogBuilder

/** Donations: Cashfree for India (UPI, Indian cards), Buy Me a Coffee elsewhere. */
object Support {
    const val INDIA_URL = "https://payments.cashfree.com/forms/supportdoorman"
    const val COFFEE_URL = "https://buymeacoffee.com/darsaliq00"

    fun pick(c: Context) {
        val options = arrayOf(
            "India: UPI, cards, netbanking (Cashfree)",
            "Other countries: Buy Me a Coffee",
        )
        MaterialAlertDialogBuilder(c)
            .setTitle("Support Doorman")
            .setItems(options) { _, i -> open(c, if (i == 0) INDIA_URL else COFFEE_URL) }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun open(c: Context, url: String) = c.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
}
