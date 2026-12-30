package com.msinfotech.doorman

import android.nfc.NdefMessage
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.nfc.tech.NdefFormatable
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import java.io.ByteArrayOutputStream

/** Writes a WiFi onto an NFC sticker: an Android phone held against it asks whether to join. */
object NfcTag {
    fun has(a: MainActivity) = NfcAdapter.getDefaultAdapter(a) != null

    /** A WiFi Simple Configuration credential, as Android reads it from a sticker. */
    fun payload(ssid: String, key: String, open: Boolean): ByteArray {
        fun field(id: Int, v: ByteArray) = byteArrayOf((id shr 8).toByte(), id.toByte(), (v.size shr 8).toByte(), v.size.toByte()) + v
        fun two(v: Int) = byteArrayOf((v shr 8).toByte(), v.toByte())
        val c = ByteArrayOutputStream()
        c.write(field(0x1026, byteArrayOf(1)))                          // network index
        c.write(field(0x1045, ssid.toByteArray()))
        c.write(field(0x1003, two(if (open) 0x0001 else 0x0020)))       // open, or WPA2 with a password
        c.write(field(0x100F, two(if (open) 0x0001 else 0x0008)))       // none, or AES
        c.write(field(0x1027, if (open) ByteArray(0) else key.toByteArray()))
        c.write(field(0x1020, ByteArray(6) { -1 }))                     // for any device
        return field(0x100E, c.toByteArray())
    }

    fun message(ssid: String, key: String, open: Boolean) =
        NdefMessage(arrayOf(NdefRecord.createMime("application/vnd.wfa.wsc", payload(ssid, key, open))))

    fun write(a: MainActivity, ssid: String, key: String, encryption: String, changes: Boolean) {
        val nfc = NfcAdapter.getDefaultAdapter(a) ?: run { a.toast("This phone has no NFC"); return }
        if (!nfc.isEnabled) { a.info("NFC is off", "Turn on NFC in the phone's settings, then try again."); return }
        if (encryption.startsWith("sae") && !encryption.contains("mixed")) {
            a.info("Not with WPA3 only", "Stickers can only hold a WPA2 password. Set \"$ssid\" to WPA2 or WPA2/WPA3, or use the QR code."); return
        }
        var dialog: AlertDialog? = null
        val msg = message(ssid, key, encryption == "none")
        fun stop() { try { nfc.disableReaderMode(a) } catch (e: Exception) { } }
        val flags = NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_F or NfcAdapter.FLAG_READER_NFC_V
        dialog = MaterialAlertDialogBuilder(a).setTitle("Hold a sticker against the phone")
            .setMessage("Writes \"$ssid\" and its password onto it. Anything that was on the sticker is replaced.\n\n" +
                "Android phones that are held against it ask whether to join. iPhones don't read WiFi from stickers: show them the QR code." +
                if (changes) "\n\nThis WiFi gets a new password by itself now and then: the sticker has to be written again each time." else "")
            .setNegativeButton("Cancel", null).setOnDismissListener { stop() }.show()
        nfc.enableReaderMode(a, { tag ->
            val error = put(tag, msg)
            a.runOnUiThread {
                if (error != null) a.toast(error)
                else { dialog?.dismiss(); a.info("The sticker is ready", "Try it: hold an unlocked Android phone against it. Whoever can touch the sticker can read the password, so use it for guests only.") }
            }
        }, flags, null)
    }

    /** Returns what went wrong, or null. */
    private fun put(tag: Tag, msg: NdefMessage): String? {
        try {
            val ndef = Ndef.get(tag)
            if (ndef != null) {
                ndef.connect()
                try {
                    if (!ndef.isWritable) return "This sticker is locked: it can't be written"
                    val size = msg.toByteArray().size
                    if (ndef.maxSize < size) return "This sticker is too small: it has ${ndef.maxSize} bytes, this needs $size"
                    ndef.writeNdefMessage(msg)
                } finally { try { ndef.close() } catch (e: Exception) { } }
                return null
            }
            val empty = NdefFormatable.get(tag) ?: return "This kind of sticker doesn't work. Use an NTAG213, 215 or 216"
            empty.connect()
            try { empty.format(msg) } finally { try { empty.close() } catch (e: Exception) { } }
            return null
        } catch (e: Exception) { return "Didn't work: hold the sticker still and try again" }
    }
}
