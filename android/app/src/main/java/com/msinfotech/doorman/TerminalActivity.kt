package com.msinfotech.doorman

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Rect
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import tsbridge.Tsbridge
import java.net.URI
import javax.net.SocketFactory

/**
 * The router's command line in a terminal of its own (Termux's), with the keys
 * a phone keyboard lacks. The router starts an SSH server for this one session
 * and lets in only a key made for it (SshConnection); older routers start a ttyd
 * with a password used once, like the terminal in the web view (RouterActivity),
 * which stays in the menu.
 *
 * Tabs are shells of their own on the same SSH connection (ttyd has only one).
 * When the connection breaks, every tab gets a new shell by itself, but only
 * while the terminal is on the screen.
 */
class TerminalActivity : AppCompatActivity() {
    private lateinit var term: TerminalView
    private lateinit var progress: LinearProgressIndicator
    private lateinit var again: MaterialButton
    private lateinit var toolbar: MaterialToolbar
    private lateinit var keys: LinearLayout
    private lateinit var strip: LinearLayout

    /** One shell and what it showed. [link]: null while it isn't connected. */
    private class Tab(val number: Int, val session: TerminalSession) { var link: TerminalLink? = null }
    private val tabs = mutableListOf<Tab>()
    private lateinit var tab: Tab
    private val session get() = tab.session

    /** The SSH connection the tabs share; null with ttyd and while there is none. */
    private var host: SshHost? = null
    private var connecting: Job? = null
    /** Waits for the first shell of a new connection. */
    private var opening: CompletableDeferred<Unit>? = null
    private var openedAt = 0L
    /** This connection was made after one broke, not asked for. */
    private var byItself = false
    private var visible = false
    /** The connection broke while the terminal wasn't on the screen. */
    private var reconnectLater = false
    /** The web terminal took over: its session must not be ended from here. */
    private var handedOver = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val match = ViewGroup.LayoutParams.MATCH_PARENT
        val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
        toolbar = MaterialToolbar(this).apply {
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
                    R.id.menu_tab -> newTab()
                    R.id.menu_new -> newSession()
                    R.id.menu_reload -> connect()
                    R.id.menu_web -> useWeb()
                }
                true
            }
        }
        progress = LinearProgressIndicator(this).apply { isIndeterminate = true }
        tab = Tab(1, TerminalSession(client)).also { tabs += it }
        strip = LinearLayout(this).apply { setBackgroundColor(KEYS_BACK) }
        term = TerminalView(this, null).apply {
            isFocusable = true
            isFocusableInTouchMode = true
            contentDescription = "Terminal"
            setTerminalViewClient(client)
            setTextSize(pixels(Prefs(context).terminalTextSize))
            attachSession(session)
            // A view squeezed to nothing (keyboard open while turning the phone) loses the focus, and with it the keys.
            addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ -> if (v.height > 0 && !v.hasFocus()) v.post { v.requestFocus() } }
        }
        again = MaterialButton(this).apply {
            text = "Connect again"
            isAllCaps = false
            visibility = View.GONE
            setOnClickListener { connectAgain() }
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            addView(toolbar, LinearLayout.LayoutParams(match, wrap))
            addView(HorizontalScrollView(context).apply {
                isHorizontalScrollBarEnabled = false
                setBackgroundColor(KEYS_BACK)
                addView(strip)
            }, LinearLayout.LayoutParams(match, wrap))
            addView(progress, LinearLayout.LayoutParams(match, wrap))
            // Termux's view draws only the text, on whatever is behind it.
            addView(FrameLayout(context).apply {
                setBackgroundColor(Color.BLACK)
                addView(term, FrameLayout.LayoutParams(match, match).apply { setMargins(dp(4), dp(4), dp(4), 0) })
            }, LinearLayout.LayoutParams(match, 0, 1f))
            addView(again, LinearLayout.LayoutParams(match, wrap).apply { setMargins(dp(12), dp(4), dp(12), dp(4)) })
            keys = keyRows()
            addView(keys, LinearLayout.LayoutParams(match, wrap))
        })
        fit(resources.configuration)
        term.requestFocus()
        connect()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        fit(newConfig)
    }

    /** On its side a phone has hardly any height left above the keyboard: no title bar and one row of keys. */
    private fun fit(c: Configuration) {
        val low = c.orientation == Configuration.ORIENTATION_LANDSCAPE && c.screenHeightDp < 480
        toolbar.visibility = if (low) View.GONE else View.VISIBLE
        keys.orientation = if (low) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
        for (i in 0 until keys.childCount) keys.getChildAt(i).layoutParams =
            if (low) LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            else LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
    }

    // --- Connection ---

    /** End this tab's session and start with an empty screen. */
    private fun newSession() {
        term.stopTextSelectionMode()
        // A full reset of the terminal, also of what was scrolled out of it.
        val reset = "\u001bc\u001b[H\u001b[2J\u001b[3J".toByteArray()
        session.append(reset, reset.size)
        val h = host
        if (h == null || h.broken) { connect(); return }
        drop(tab)
        openShell(tab, h)
    }

    // --- Tabs ---

    private fun newTab() {
        val h = host
        if (h == null) {
            toast(if (tab.link != null) "With ttyd the router allows one terminal at a time" else "The terminal isn't connected")
            return
        }
        if (tabs.size >= MAX_TABS) { toast("$MAX_TABS tabs at most"); return }
        val t = Tab((1..MAX_TABS).first { n -> tabs.none { it.number == n } }, TerminalSession(client))
        tabs.add(tabs.count { it.number < t.number }, t)
        show(t)
        openShell(t, h)
    }

    private fun show(t: Tab) {
        term.stopTextSelectionMode()
        hold(false, false)
        tab = t
        term.attachSession(t.session)
        term.onScreenUpdated()
        term.requestFocus()
        drawTabs()
        updateAgain()
    }

    private fun closeTab(t: Tab) {
        if (tabs.size < 2) return
        drop(t)
        val i = tabs.indexOf(t)
        tabs.remove(t)
        if (t === tab) show(tabs[i.coerceAtMost(tabs.size - 1)]) else drawTabs()
    }

    /** Only with more than one: a phone has little height to spare. */
    private fun drawTabs() {
        strip.removeAllViews()
        if (tabs.size < 2) return
        for (t in tabs) {
            val on = t === tab
            fun part(label: String, name: String, left: Int, right: Int, press: () -> Unit) = TextView(this).apply {
                text = label
                contentDescription = name
                isSelected = on
                isFocusable = false      // the terminal keeps the focus
                gravity = Gravity.CENTER
                textSize = 13f
                setTextColor(if (on) Color.WHITE else Color.LTGRAY)
                setPadding(dp(left), 0, dp(right), 0)
                setOnClickListener { press() }
            }
            strip.addView(LinearLayout(this).apply {
                if (on) setBackgroundColor(KEY_ON)
                addView(part("Shell ${t.number}", "Shell ${t.number}", 14, 6) { if (t !== tab) show(t) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)))
                addView(part("✕", "Close shell ${t.number}", 8, 14) { closeTab(t) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)))
            })
        }
        val now = strip.getChildAt(tabs.indexOf(tab))
        strip.post { now.requestRectangleOnScreen(Rect(0, 0, now.width, now.height), true) }
    }

    /** "Connect again" belongs to a tab without a shell. */
    private fun updateAgain() {
        again.visibility = if (tab.link == null && connecting?.isActive != true && !reconnectLater) View.VISIBLE else View.GONE
    }

    /** "Connect again": this tab only, while the others are still connected. */
    private fun connectAgain() {
        val h = host
        if (h != null && !h.broken) openShell(tab, h) else connect()
    }

    // --- Connecting ---

    private fun connect() {
        connecting?.cancel()
        reconnectLater = false
        again.visibility = View.GONE
        progress.visibility = View.VISIBLE
        connecting = lifecycleScope.launch {
            try { start(); byItself = false } catch (e: CancellationException) { throw e } catch (e: Exception) { disconnect(); failed(e.message) }
        }
    }

    /**
     * The connection broke: every tab gets a new shell. Not for one that was itself made this way and broke at once:
     * then another phone has opened the terminal, and the two would keep throwing each other out.
     */
    private fun lost(error: String) {
        disconnect()
        if (byItself && SystemClock.elapsedRealtime() - openedAt < 30_000) { ended("The session has ended: $error."); return }
        say("The connection was lost. Connecting again…")
        reconnect()
    }

    private fun reconnect() {
        connecting?.cancel()
        reconnectLater = !visible
        if (!visible) return
        again.visibility = View.GONE
        progress.visibility = View.VISIBLE
        connecting = lifecycleScope.launch {
            var why: String? = null
            for (wait in RETRY_SECONDS) {
                delay(wait * 1000L)
                // Locked with a fingerprint: that is asked once, not at every try.
                if (Prefs(this@TerminalActivity).lockMode == AppLock.ACTIONS && why != null) break
                try { start(); byItself = true; return@launch } catch (e: CancellationException) { throw e } catch (e: Exception) { disconnect(); why = e.message }
            }
            connecting = null
            ended("Couldn't connect again: ${why ?: "no answer from the router"}")
        }
    }

    /** A new connection, with a shell for every tab. Returns when the first one is there. */
    private suspend fun start() {
        disconnect()
        val first = CompletableDeferred<Unit>()
        opening = first
        try {
            val api = Api(this)
            // Reached through another router: the terminal isn't, so straight to it, at home.
            val near = Relay.near(this, Prefs(this).current)
            val address = near ?: URI(Prefs(this).routerUrl).host
            val direct = api.direct || near != null
            if (!api.direct) Tailnet.ensureUp(this)
            // Through the app's own Tailscale only with a library that can pass SSH along.
            val key = if (direct || Tailnet.canForward) withContext(Dispatchers.Default) { SshHost.Key() } else null
            val t = api.post("terminal", JSONObject().apply { key?.let { put("key", it.public) } })
            val port = t.optInt("port")
            val auth = t.optString("auth")
            val token = auth.removePrefix("Basic ")
            // Home WiFi without internet while mobile data is on: this must use the WiFi.
            val sockets = Lan.networkFor(this, address)?.socketFactory.takeIf { direct } ?: SocketFactory.getDefault()
            if (key != null && t.optBoolean("ssh")) {
                val known = t.optJSONArray("hostkeys")?.strings().orEmpty(); val user = t.optString("user", "root")
                val h = if (direct) SshHost(sockets, address, port, user, key, known)
                    else SshHost(sockets, "127.0.0.1", Tailnet.forward("$address:$port"), user, key, known)
                host = h
                for (x in tabs) openShell(x, h)
            } else {
                // ttyd takes one visitor.
                for (x in tabs.filter { it !== tab }) closeTab(x)
                if (direct) openLink(tab) { open, out, end -> TtydConnection(sockets, address, port, mapOf("Authorization" to auth), token, open, out, end) }
                else {
                    // The app's own Tailscale has no sockets for Android; its local proxy does the same (tsbridge/proxy.go).
                    val (local, secret) = withContext(Dispatchers.IO) { Tsbridge.startWeb("$address:$port", "/", auth) }.split("|")
                    openLink(tab) { open, out, end ->
                        TtydConnection(SocketFactory.getDefault(), "127.0.0.1", local.toInt(), mapOf("Cookie" to "dg_proxy=$secret"), token, open, out, end)
                    }
                }
            }
            first.await()
            openedAt = SystemClock.elapsedRealtime()
        } finally { opening = null }
    }

    private fun openShell(t: Tab, h: SshHost) = openLink(t) { open, out, end -> SshConnection(h, open, out, end) }

    private fun openLink(t: Tab, make: (() -> Unit, (ByteArray) -> Unit, (String?) -> Unit) -> TerminalLink) {
        var opened = false
        val link = make(
            {
                opened = true
                progress.visibility = View.GONE
                // The size can have changed since the connection was asked for.
                t.session.setRemote(t.link)
                t.link?.resize(t.session.columns, t.session.rows)
                opening?.complete(Unit)
            },
            { t.session.append(it, it.size) },
            { error ->
                t.session.setRemote(null)
                t.link = null
                val waits = opening?.takeIf { it.isActive }
                when {
                    // No connection at all: start() says so, once for all tabs.
                    !opened && waits != null -> waits.completeExceptionally(java.io.IOException(error ?: "no answer from the router"))
                    error != null && (opened || host?.broken != false) -> lost(error)
                    // "exit" in one of several: its tab goes too.
                    error == null && tabs.size > 1 -> closeTab(t)
                    else -> say("The session has ended" + (if (error == null) "." else ": $error."), t)
                }
                updateAgain()
            })
        t.link = link
        updateAgain()
        link.open(t.session.columns, t.session.rows)
    }

    private fun drop(t: Tab) {
        t.session.setRemote(null)
        t.link?.close()
        t.link = null
    }

    private fun disconnect() {
        tabs.forEach { drop(it) }
        host?.close()
        host = null
    }

    /** It never started: say why, all of it. */
    private fun failed(why: String?) {
        progress.visibility = View.GONE
        again.visibility = View.VISIBLE
        if (isFinishing) return
        if (why?.contains("needs ttyd") == true) { needsTtyd(); return }
        MaterialAlertDialogBuilder(this).setTitle("Terminal").setMessage("Can't open it: ${why ?: "no answer from the router"}")
            .setPositiveButton("OK", null).show()
    }

    /** An older Doorman on the router always wants ttyd; a newer one only when the router's SSH server is too old (terminal.uc). */
    private fun needsTtyd() {
        lifecycleScope.launch {
            val have = try { withTimeoutOrNull(5000) { Api(this@TerminalActivity).get("agent_version").optString("installed") } }
                catch (e: CancellationException) { throw e } catch (e: Exception) { null }.orEmpty()
            val old = have.isNotEmpty() && Updater.newer("4.8.0", have)
            MaterialAlertDialogBuilder(this@TerminalActivity).setTitle(if (old) "Update Doorman on the router" else "The terminal needs ttyd")
                .setMessage((if (old) "This router has Doorman $have. Since 4.8.0 the terminal needs nothing extra on OpenWrt 25.12 and newer, so update Doorman on the router first.\n\nOr install ttyd, "
                    else "The SSH server on this router is too old for this, or missing. ttyd is ") +
                    "a package of about 1 MB. It only runs while the terminal is open.")
                .setPositiveButton(if (old) "OK" else "Install") { _, _ -> if (!old) installTtyd() }
                .setNegativeButton(if (old) "Install ttyd" else "Cancel") { _, _ -> if (old) installTtyd() }.show()
        }
    }

    private fun installTtyd() {
        progress.visibility = View.VISIBLE
        again.visibility = View.GONE
        lifecycleScope.launch {
            try {
                val api = Api(this@TerminalActivity)
                api.post("pkg_install", JSONObject().put("name", "ttyd"))
                var state = "running"
                for (i in 0 until 90) {
                    kotlinx.coroutines.delay(2000)
                    state = try { api.get("pkg_job").optString("state") } catch (e: Exception) { "running" }
                    if (state != "running") break
                }
                if (state == "done") connect() else failed("ttyd wasn't installed. Store shows why")
            } catch (e: kotlinx.coroutines.CancellationException) { throw e
            } catch (e: Exception) { failed(e.message) }
        }
    }

    private fun ended(text: String) {
        progress.visibility = View.GONE
        again.visibility = View.VISIBLE
        say(text)
    }

    /** A line of the app's own, in every tab or only in [only]. */
    private fun say(text: String, only: Tab? = null) {
        val b = "\r\n[$text]\r\n".toByteArray()
        for (t in tabs) if (only == null || t === only) t.session.append(b, b.size)
    }

    /**
     * A phone's WiFi sleeps between two key presses, and what the router sends back then waits for it to wake up,
     * often 100 ms and more. Not while the terminal is on the screen.
     */
    private val awake by lazy {
        val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            else @Suppress("DEPRECATION") WifiManager.WIFI_MODE_FULL_HIGH_PERF
        (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager).createWifiLock(mode, "Doorman:terminal")
            .apply { setReferenceCounted(false) }
    }

    override fun onStart() {
        super.onStart()
        awake.acquire()
        visible = true
        if (reconnectLater) reconnect()
    }

    override fun onStop() {
        visible = false
        awake.release()
        super.onStop()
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
        if (tab.link == null) { toast("The terminal isn't connected"); return }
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
        isFocusable = false      // the terminal keeps the focus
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
        // Tabs in the background keep writing, but only the one on the screen is drawn.
        override fun onTextChanged(changedSession: TerminalSession) { if (changedSession === session) term.onScreenUpdated() }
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
        private const val MAX_TABS = 6
        private val RETRY_SECONDS = listOf(0, 2, 4, 8, 15, 15)
        private val KEYS_BACK = Color.rgb(24, 24, 27)
        private val KEY_ON = Color.rgb(37, 99, 235)

        fun open(c: Context) = c.startActivity(Intent(c, TerminalActivity::class.java))
    }
}
