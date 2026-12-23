package com.msinfotech.doorman

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.termux.terminal.KeyHandler
import com.termux.terminal.TerminalSession
import com.termux.terminal.TerminalSessionClient
import com.termux.view.TerminalView
import com.termux.view.TerminalViewClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tsbridge.Tsbridge
import java.net.URI
import javax.net.SocketFactory

/**
 * The router's command line in a terminal of its own (Termux's), with the keys
 * a phone keyboard lacks. The router's side is the same as for the terminal in
 * the web view (RouterActivity): a ttyd for this one session, with a password
 * used once. That one stays in the menu.
 */
class TerminalActivity : AppCompatActivity() {
    private lateinit var term: TerminalView
    private lateinit var progress: LinearProgressIndicator
    private lateinit var again: MaterialButton
    private lateinit var session: TerminalSession
    private var connection: TtydConnection? = null
    private var connecting: Job? = null
    /** The web terminal took over: its session must not be ended from here. */
    private var handedOver = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        val toolbar = MaterialToolbar(this).apply {
            title = "Terminal"
            if (Prefs(context).current?.direct == true) subtitle = "Direct connection"
            setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material)
            navigationContentDescription = "Back"
            setNavigationOnClickListener { finish() }
            inflateMenu(R.menu.terminal_native)
            setOnMenuItemClickListener {
                when (it.itemId) {
                    R.id.menu_paste -> paste()
                    R.id.menu_copy -> copy(session.emulator?.screen?.transcriptText.orEmpty())
                    R.id.menu_reload -> connect()
                    R.id.menu_web -> useWeb()
                }
                true
            }
        }
        progress = LinearProgressIndicator(this).apply { isIndeterminate = true }
        session = TerminalSession(client)
        term = TerminalView(this, null).apply {
            isFocusable = true
            isFocusableInTouchMode = true
            contentDescription = "Terminal"
            setTerminalViewClient(client)
            setTextSize(pixels(Prefs(context).terminalTextSize))
            attachSession(session)
        }
        again = MaterialButton(this).apply {
            text = "Connect again"
            isAllCaps = false
            visibility = View.GONE
            setOnClickListener { connect() }
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            addView(toolbar, LinearLayout.LayoutParams(match, wrap))
            addView(progress, LinearLayout.LayoutParams(match, wrap))
            addView(term, LinearLayout.LayoutParams(match, 0, 1f))
            addView(again, LinearLayout.LayoutParams(match, wrap).apply { setMargins(dp(12), dp(4), dp(12), dp(4)) })
            addView(keyRows(), LinearLayout.LayoutParams(match, wrap))
        })
        term.requestFocus()
        connect()
    }

    // --- Connection ---

    private fun connect() {
        connecting?.cancel()
        disconnect()
        again.visibility = View.GONE
        progress.visibility = View.VISIBLE
        connecting = lifecycleScope.launch {
            try {
                val api = Api(this@TerminalActivity)
                val host = URI(Prefs(this@TerminalActivity).routerUrl).host
                if (!api.direct) Tailnet.ensureUp(this@TerminalActivity)
                val t = api.post("terminal")
                val port = t.optInt("port")
                val auth = t.optString("auth")
                val token = auth.removePrefix("Basic ")
                val c = if (api.direct) {
                    // Home WiFi without internet while mobile data is on: this must use the WiFi.
                    val sockets = Lan.networkFor(this@TerminalActivity, host)?.socketFactory ?: SocketFactory.getDefault()
                    link(sockets, host, port, mapOf("Authorization" to auth), token)
                } else {
                    // The app's own Tailscale has no sockets for Android; its local proxy does the same (tsbridge/proxy.go).
                    val (local, secret) = withContext(Dispatchers.IO) { Tsbridge.startWeb("$host:$port", "/", auth) }.split("|")
                    link(SocketFactory.getDefault(), "127.0.0.1", local.toInt(), mapOf("Cookie" to "dg_proxy=$secret"), token)
                }
                connection = c
                c.open(session.columns, session.rows)
            } catch (e: CancellationException) { throw e
            } catch (e: Exception) { failed(e.message) }
        }
    }

    private fun link(sockets: SocketFactory, host: String, port: Int, headers: Map<String, String>, token: String): TtydConnection {
        var opened = false
        return TtydConnection(sockets, host, port, headers, token,
            onOpen = {
                opened = true
                progress.visibility = View.GONE
                // The size can have changed since the connection was asked for.
                session.setRemote(connection)
                connection?.resize(session.columns, session.rows)
            },
            onOutput = { session.append(it, it.size) },
            onClosed = { error ->
                session.setRemote(null)
                connection = null
                if (!opened) failed(error)
                else ended(if (error == null) "The session has ended." else "The session has ended: $error.")
            })
    }

    private fun disconnect() {
        session.setRemote(null)
        connection?.close()
        connection = null
    }

    /** It never started: say why, all of it. */
    private fun failed(why: String?) {
        progress.visibility = View.GONE
        again.visibility = View.VISIBLE
        if (isFinishing) return
        MaterialAlertDialogBuilder(this).setTitle("Terminal").setMessage("Can't open it: ${why ?: "no answer from the router"}")
            .setPositiveButton("OK", null).show()
    }

    private fun ended(text: String) {
        progress.visibility = View.GONE
        again.visibility = View.VISIBLE
        val b = "\r\n[$text]\r\n".toByteArray()
        session.append(b, b.size)
    }

    private fun useWeb() {
        // In this order: the web terminal asks the router for a session of its own.
        handedOver = true
        connecting?.cancel()
        disconnect()
        Tsbridge.stopProxy()
        startActivity(Intent(this, RouterActivity::class.java).putExtra(RouterActivity.MODE, RouterActivity.TERMINAL))
        finish()
    }

    override fun onDestroy() {
        disconnect()
        if (!handedOver) {
            Tsbridge.stopProxy()
            // End the session on the router right away.
            val app = applicationContext
            CoroutineScope(Dispatchers.IO).launch { try { Api(app).post("terminal_stop") } catch (e: Exception) { } }
        }
        super.onDestroy()
    }

    // --- Copy and paste ---

    private fun copy(text: String) {
        if (text.isBlank()) { toast("Nothing to copy yet"); return }
        (getSystemService(CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("Terminal", text))
        toast("Copied")
    }

    private fun paste() {
        if (connection == null) { toast("The terminal isn't connected"); return }
        pasteClipboard(this) { session.emulator?.paste(it) }
    }

    // --- Text size ---

    private fun pixels(sp: Float) = (sp * resources.displayMetrics.density * resources.configuration.fontScale).toInt().coerceAtLeast(4)

    private fun zoom(bigger: Boolean) {
        val p = Prefs(this)
        val size = (p.terminalTextSize + if (bigger) 1 else -1).coerceIn(6f, 32f)
        if (size == p.terminalTextSize) return
        p.terminalTextSize = size
        term.setTextSize(pixels(size))
    }

    // --- The keys a phone keyboard lacks ---

    private var ctrl = false
    private var alt = false
    private lateinit var ctrlKey: TextView
    private lateinit var altKey: TextView

    private fun keyRows() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setBackgroundColor(KEYS_BACK)
        addView(keyRow(
            key("ESC", "Escape") { press(KeyEvent.KEYCODE_ESCAPE) }, key("/", "Slash") { type('/') }, key("-", "Minus") { type('-') },
            key("HOME", "Home") { press(KeyEvent.KEYCODE_MOVE_HOME) }, key("↑", "Up", true) { press(KeyEvent.KEYCODE_DPAD_UP) },
            key("END", "End") { press(KeyEvent.KEYCODE_MOVE_END) }, key("PGUP", "Page up", true) { press(KeyEvent.KEYCODE_PAGE_UP) }))
        ctrlKey = key("CTRL", "Control, for the next key") { hold(!ctrl, alt) }
        altKey = key("ALT", "Alt, for the next key") { hold(ctrl, !alt) }
        addView(keyRow(
            key("TAB", "Tab") { press(KeyEvent.KEYCODE_TAB) }, ctrlKey, altKey,
            key("←", "Left", true) { press(KeyEvent.KEYCODE_DPAD_LEFT) }, key("↓", "Down", true) { press(KeyEvent.KEYCODE_DPAD_DOWN) },
            key("→", "Right", true) { press(KeyEvent.KEYCODE_DPAD_RIGHT) }, key("PGDN", "Page down", true) { press(KeyEvent.KEYCODE_PAGE_DOWN) }))
    }

    private fun keyRow(vararg keys: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        keys.forEach { addView(it, LinearLayout.LayoutParams(0, dp(42), 1f)) }
    }

    /** One key. With [repeats], holding it presses it again and again. */
    private fun key(label: String, name: String, repeats: Boolean = false, onPress: () -> Unit) = TextView(this).apply {
        text = label
        contentDescription = name
        gravity = Gravity.CENTER
        textSize = 13f
        maxLines = 1
        setTextColor(Color.WHITE)
        val tv = android.util.TypedValue()
        context.theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)
        foreground = context.getDrawable(tv.resourceId)
        setOnClickListener { performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP); onPress() }
        if (repeats) setOnLongClickListener {
            post(object : Runnable {
                override fun run() { if (isPressed) { onPress(); postDelayed(this, 70) } }
            })
            true
        }
    }

    /** CTRL and ALT stay on for the next key only. */
    private fun hold(c: Boolean, a: Boolean) {
        ctrl = c; alt = a
        ctrlKey.setBackgroundColor(if (c) KEY_ON else Color.TRANSPARENT)
        altKey.setBackgroundColor(if (a) KEY_ON else Color.TRANSPARENT)
    }

    private fun press(keyCode: Int) {
        if (term.mEmulator == null) return
        term.stopTextSelectionMode()
        term.handleKeyCode(keyCode, (if (ctrl) KeyHandler.KEYMOD_CTRL else 0) or (if (alt) KeyHandler.KEYMOD_ALT else 0))
        hold(false, false)
    }

    private fun type(c: Char) {
        if (term.mEmulator == null) return
        term.inputCodePoint(c.code, false, false)
    }

    private fun showKeyboard() {
        term.requestFocus()
        (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(term, 0)
    }

    // --- What Termux's terminal asks and tells ---

    private val client = object : TerminalSessionClient, TerminalViewClient {
        override fun onTextChanged(changedSession: TerminalSession) = term.onScreenUpdated()
        override fun onColorsChanged(session: TerminalSession) = term.invalidate()
        override fun onCopyTextToClipboard(session: TerminalSession, text: String?) = copy(text.orEmpty())
        override fun onPasteTextFromClipboard(session: TerminalSession?) = paste()
        override fun onBell(session: TerminalSession) { term.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }
        override fun onTitleChanged(changedSession: TerminalSession) {}
        override fun onSessionFinished(finishedSession: TerminalSession) {}
        override fun onTerminalCursorStateChange(state: Boolean) {}
        override fun getTerminalCursorStyle(): Int? = null

        override fun onScale(scale: Float): Float {
            if (scale in 0.9f..1.1f) return scale
            zoom(scale > 1f)
            return 1f
        }
        override fun onSingleTapUp(e: MotionEvent?) = showKeyboard()
        override fun onLongPress(event: MotionEvent?) = false       // selects text
        override fun copyModeChanged(copyMode: Boolean) {}
        override fun onEmulatorSet() {}
        override fun isTerminalViewSelected() = true
        override fun shouldBackButtonBeMappedToEscape() = false
        // Some keyboards (Samsung's) otherwise hold back what is typed, see TerminalView.onCreateInputConnection.
        override fun shouldEnforceCharBasedInput() = true
        override fun shouldUseCtrlSpaceWorkaround() = false
        override fun onKeyDown(keyCode: Int, e: KeyEvent?, session: TerminalSession?) = false
        override fun onKeyUp(keyCode: Int, e: KeyEvent?) = false
        override fun onCodePoint(codePoint: Int, ctrlDown: Boolean, session: TerminalSession?) = false

        // One key press asks more than once, so CTRL and ALT go off after it, not at the first question.
        override fun readControlKey() = ctrl.also { if (it) term.post { hold(false, false) } }
        override fun readAltKey() = alt.also { if (it) term.post { hold(false, false) } }
        override fun readShiftKey() = false
        override fun readFnKey() = false

        override fun logError(tag: String?, message: String?) {}
        override fun logWarn(tag: String?, message: String?) {}
        override fun logInfo(tag: String?, message: String?) {}
        override fun logDebug(tag: String?, message: String?) {}
        override fun logVerbose(tag: String?, message: String?) {}
        override fun logStackTraceWithMessage(tag: String?, message: String?, e: Exception?) {}
        override fun logStackTrace(tag: String?, e: Exception?) {}
    }

    companion object {
        private val KEYS_BACK = Color.rgb(24, 24, 27)
        private val KEY_ON = Color.rgb(37, 99, 235)

        fun open(c: Context) = c.startActivity(Intent(c, TerminalActivity::class.java))
    }
}
