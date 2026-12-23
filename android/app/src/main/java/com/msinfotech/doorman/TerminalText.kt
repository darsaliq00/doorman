package com.msinfotech.doorman

import android.content.ClipData
import android.content.ClipboardManager
import android.graphics.Typeface
import android.view.View
import android.webkit.WebView
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.json.JSONObject
import org.json.JSONTokener

/**
 * Copy and paste for the terminal in the browser view (RouterActivity). Its page (ttyd with xterm.js) can't select
 * text by touch, and a page over plain http may not use the clipboard, so the
 * app does both itself. ttyd keeps its terminal in window.term.
 */
class TerminalText(private val a: AppCompatActivity, private val web: WebView) {
    private val clipboard = a.getSystemService(AppCompatActivity.CLIPBOARD_SERVICE) as ClipboardManager

    init {
        // A long press opened Android's text menu, which can't see the terminal's text.
        web.setOnLongClickListener { copy(); true }
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
    }

    /** Show the terminal's text where Android can select it. */
    fun copy() = web.evaluateJavascript(READ) { answer ->
        if (a.isFinishing) return@evaluateJavascript
        val text = JSONTokener(answer ?: "null").nextValue() as? String
        when {
            text == null -> toast("The terminal isn't open yet")
            text.isBlank() -> toast("Nothing to copy yet")
            else -> show(text)
        }
    }

    private fun show(text: String) {
        val pad = (20 * a.resources.displayMetrics.density).toInt()
        val view = TextView(a).apply {
            this.text = text
            typeface = Typeface.MONOSPACE
            textSize = 12f
            setTextIsSelectable(true)
            setPadding(pad, pad / 2, pad, pad / 2)
        }
        val scroll = ScrollView(a).apply { addView(view) }
        MaterialAlertDialogBuilder(a)
            .setTitle("Hold the text to select")
            .setView(scroll)
            .setPositiveButton("Copy all") { _, _ ->
                clipboard.setPrimaryClip(ClipData.newPlainText("Terminal", text))
                toast("Copied")
            }
            .setNegativeButton("Close", null)
            .show()
        scroll.post { scroll.scrollTo(0, view.height) }   // the newest lines
    }

    /** Type the phone's clipboard at the prompt. */
    fun paste() = pasteClipboard(a) { send(it) }

    private fun send(text: String) {
        web.requestFocus()
        web.evaluateJavascript("window.term ? (term.paste(${JSONObject.quote(text)}), term.focus(), 1) : 0") {
            if (it != "1") toast("The terminal isn't open yet")
        }
    }

    private fun toast(s: String) = Toast.makeText(a, s, Toast.LENGTH_SHORT).show()

    private companion object {
        /** The whole scrollback; a line that was wrapped at the edge comes back in one piece. */
        const val READ = """(function () {
            if (!window.term) return null;
            var b = term.buffer.active, out = '';
            for (var i = 0; i < b.length; i++) {
                var line = b.getLine(i), next = b.getLine(i + 1);
                if (i && !line.isWrapped) out += '\n';
                out += line.translateToString(!(next && next.isWrapped));
            }
            return out.replace(/\s+$/, '');
        })()"""
    }
}

/** Hands the phone's clipboard to [send]; several lines ask first, because a terminal runs each of them. */
fun pasteClipboard(a: AppCompatActivity, send: (String) -> Unit) {
    val clipboard = a.getSystemService(AppCompatActivity.CLIPBOARD_SERVICE) as ClipboardManager
    val clip = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(a)?.toString().orEmpty()
    // Without line breaks around it, a single command waits for Enter.
    val text = clip.replace("\r\n", "\n").trim('\n', '\r')
    if (text.isBlank()) { a.toast("The clipboard is empty"); return }
    val lines = text.lines().size
    if (lines == 1) { send(text); return }
    MaterialAlertDialogBuilder(a)
        .setTitle("Paste $lines lines?")
        .setMessage("The router runs each line right away, except the last one.\n\n" + text.take(600) + if (text.length > 600) "…" else "")
        .setPositiveButton("Paste") { _, _ -> send(text) }
        .setNegativeButton("Cancel", null)
        .show()
}
