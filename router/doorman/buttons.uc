// Doorman buttons in Telegram and Discord: approve, allow for 24 hours or block a new
// device right under its alert (push.uc), and undo that for 5 minutes.
//
// The router asks Telegram whether a button was tapped (getUpdates), so nothing
// is opened to the internet. That is done by a process of its own, "doorman
// buttons", which the watch loop starts when an alert with buttons is out and
// which ends when none is left: no memory or data is used the rest of the time.
// With the menu turned on (menu.uc) it stays, to hear when it is asked for.
//
// A button carries only what to do and a random number. What it stands for is
// a file in RAM (DIR), so old buttons do nothing after a restart, and each
// works once. Only taps by the owner of the private chat count: Telegram's
// number for the person, which can't be chosen or changed, must be the chat ID.
//
// With a Discord bot everything here is the same, but the talking is done by
// discord.uc: f.service says which one it is.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = core.RUN + '/buttons', PIDF = core.RUN + '/buttons.pid', OFFSET = core.RUN + '/buttons.offset', CALL = core.RUN + '/buttons.call';
const KEEP = 86400, UNDO = 300, OLD = 300;
const POLL = 50;                               // seconds one question waits at Telegram
const WAIT = [2, 5, 15, 30, 60];               // after errors
const NEW = ['ap', '24', 'io', 'bl'];
const DONE = { ap: 'Approved', '24': 'Allowed for 24 hours', io: 'Allowed, internet only', bl: 'Blocked' };
const STATE = { ap: 'approved', '24': 'approved', io: 'approved', bl: 'blocked' };

const SHARED = 'another router or program uses the same bot: make one for this router alone';

let push_ = () => require('doorman.push'), dev = () => require('doorman.devices');

// Buttons need a private chat: in a group others could tap them.
function possible(f) { return !!match(f.chat, /^[1-9][0-9]*$/s) && (f.service == 'telegram' || (f.service == 'discordbot' && !!match(f.dm ?? '', /^[1-9][0-9]*$/s))); }
function active(f) { return f.on && f.buttons && possible(f); }
function menu_on(f) { return f.menu && possible(f); }

function nonce() { return trim(core.sh("head -c 6 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'")); }
function path(n) { return DIR + '/' + n; }

function save(n, e) {
	core.ensure_dir(DIR);
	fs.chmod(DIR, 0700);
	core.write_json(path(n), e);
}

function all() {
	let out = {};
	for (let n in fs.lsdir(DIR) ?? []) {
		if (!match(n, /^[0-9a-f]{12}$/s)) continue;
		let e = core.read_json(path(n), null);
		if (type(e) == 'object') out[n] = e; else fs.unlink(path(n));
	}
	return out;
}

function markup(n, codes) {
	let names = { ap: '✅ Approve', '24': '⏳ 24 hours', io: '🌐 Internet only', bl: '🚫 Block', un: '↩️ Undo' };
	let row = (l) => map(l, (k) => ({ text: names[k], callback_data: k + ':' + n }));
	// Four in one row would be cut off on a phone.
	return { inline_keyboard: length(codes) > 3 ? [row(slice(codes, 0, 2)), row(slice(codes, 2))] : length(codes) ? [row(codes)] : [] };
}

function device(mac) { return filter(dev().all(), (d) => d.mac == mac)[0]; }

// Where the firewall can't keep a device apart, there is no button for it.
function fresh() { return require('doorman.only').why() ? filter(NEW, (k) => k != 'io') : NEW; }

// Buttons for the alert about this device, or null. n is the alert's own
// number, so an alert that is sent again keeps its buttons.
function offer(f, n, mac, text) {
	if (!active(f) || !core.settings().enforce || device(mac)?.state != 'pending') return null;
	let can = fresh();
	save(n, { mac, allowed: can, chat: f.chat, until: core.mono() + KEEP, text });
	return markup(n, can);
}

// The alert arrived: its number at Telegram, to take the buttons off later.
function sent(n, answer) {
	let e = core.read_json(path(n), null);
	if (e && type(answer?.result?.message_id) == 'int') save(n, { ...e, message: answer.result.message_id });
}

function drop(n) { fs.unlink(path(n)); }

// --- Talking to Telegram ---

// { ok, result } or { error, stop }. raw: { type, data } instead of a body.
// The app's requests and the process may talk at the same time: a file each.
let mine = null;
function call(f, method, body, seconds, raw) {
	if (f.service == 'discordbot') return require('doorman.discord').call(f, method, body, seconds);
	mine ??= CALL + '.' + trim(fs.readlink('/proc/self') ?? '0');
	let line = core.sh(push_().command({ url: 'https://api.telegram.org/bot' + f.token + '/' + method, body, raw }, mine, seconds));
	let answer = core.parse_json(fs.readfile(mine + '.out') ?? '', null);
	let bad = push_().outcome(f, line, mine);
	if (bad) return bad;
	return type(answer) == 'object' && answer.ok ? answer : { error: 'Telegram gave an odd answer' };
}

function edit(f, e, message, text, n, codes) {
	if (message) call(f, 'editMessageText', { chat_id: e.chat, message_id: message, text, disable_web_page_preview: true, reply_markup: markup(n, codes) });
}

function hm() { let t = localtime(); return sprintf('%02d:%02d', t.hour, t.min); }

// Do it as the app would, in the activity log too.
function act(action, body, run) {
	let audit = require('doorman.audit'), saved = audit.before(action), r = run();
	if (!r?.error) audit.record({ name: push_().conf(core.cursor()).service == 'discordbot' ? 'Discord' : 'Telegram', role: 'owner' }, action, body, {}, r, saved);
	return r;
}

function change(mac, state, hours, only) {
	return act(state == 'blocked' ? 'block' : state == 'pending' ? 'unapprove' : 'approve', { mac, hours, ...(only ? { only: true } : {}) }, () => dev().set_state(mac, state, hours, only));
}

function state_text(d) { return !d ? 'It is no longer in the list' : d.state == 'approved' ? 'Approved' : d.state == 'blocked' ? 'Blocked' : 'Waiting'; }

// One tap. Returns what the person sees for a moment, or null when that is done.
function tap(f, q) {
	let data = type(q.data) == 'string' ? q.data : '', m = match(data, /^(ap|24|io|bl|un):([0-9a-f]{12})$/s), scr = match(data, /^m:([0-9a-f]{12}):([0-9]{1,2})$/s);
	if (!m && !scr) return 'This button is not known';
	// The person and the chat, both. A stranger's tap doesn't use the button up.
	if (type(q.from?.id) != 'int' || '' + q.from.id != f.chat || '' + (q.message?.chat?.id ?? '') != f.chat) return 'You may not do this';
	if (scr) return menu_on(f) ? require('doorman.menu').tap(f, q, scr[1], +scr[2]) : 'The menu is turned off in the Doorman app';
	if (!active(f)) return 'These buttons are turned off in the Doorman app';
	let what = m[1], n = m[2], e = core.read_json(path(n), null), message = q.message?.message_id;
	if (type(message) != 'int') message = null;
	if (!e || e.until <= core.mono() || e.chat != f.chat || !(what in (e.allowed ?? []))) {
		if (message) call(f, 'editMessageReplyMarkup', { chat_id: f.chat, message_id: message, reply_markup: markup('', []) });
		if (e) drop(n);
		return 'This button is too old. Use the Doorman app';
	}
	let d = device(e.mac);
	if (what == 'un') {
		if (d?.state != e.was) { drop(n); edit(f, e, message, e.text + '\n\n' + state_text(d), n, []); return 'It was changed since then'; }
		let r = change(e.mac, 'pending');
		if (r.error) return 'Failed: ' + r.error;
		drop(n);
		let x = nonce(), can = fresh();
		save(x, { mac: e.mac, allowed: can, chat: f.chat, until: core.mono() + KEEP, text: e.text, message });
		edit(f, e, message, e.text, x, can);
		return 'Undone: it waits again';
	}
	if (d?.state != 'pending') { drop(n); edit(f, e, message, e.text + '\n\n' + state_text(d), n, []); return state_text(d) + ' already'; }
	let r = change(e.mac, STATE[what], what == '24' ? 24 : null, what == 'io');
	if (r.error) return 'Failed: ' + r.error;
	drop(n);
	let x = nonce(), text = sprintf('%s\n\n%s %s at %s', e.text, what == 'bl' ? '🚫' : '✅', DONE[what], hm());
	save(x, { mac: e.mac, allowed: ['un'], chat: f.chat, until: core.mono() + UNDO, text: e.text, was: STATE[what], message, done: text });
	edit(f, e, message, text, x, ['un']);
	return DONE[what];
}

// Buttons that are over: their time is up, or it was decided in the app.
function tidy(f) {
	for (let n, e in all()) {
		let old = e.until <= core.mono(), d = e.was ? null : device(e.mac);
		if (!old && (e.was || d?.state == 'pending')) continue;
		drop(n);
		edit(f, e, e.message, e.done ?? e.text + (d?.state == 'pending' ? '' : '\n\n' + state_text(d)), n, []);
	}
}

// --- The process ---

function running() {
	let pid = trim(fs.readfile(PIDF) ?? '');
	return !!match(pid, /^[0-9]+$/s) && index(fs.readfile('/proc/' + pid + '/cmdline') ?? '', 'buttons') >= 0;
}

// End it, also while it waits at Telegram.
function stop() {
	if (running()) system('kill ' + trim(fs.readfile(PIDF)) + ' 2>/dev/null');
	fs.unlink(PIDF);
}

// From here on, for a bot that was just linked (telegram.uc).
function begin_at(token, next) { core.write_json(OFFSET, { bot: split(token, ':')[0], next }); }

// Called by the watcher: start it when a button is out, or for the menu.
function tick() {
	let f = push_().conf(core.cursor());
	if (!active(f)) for (let n in keys(all())) drop(n);
	if (!menu_on(f) && !length(fs.lsdir(DIR) ?? [])) { if (!f.buttons || !f.on) fs.unlink(DIR + '.error'); return; }
	if (require('doorman.telegram').pending() || running()) return;
	system('/usr/bin/doorman buttons >/dev/null 2>&1 </dev/null &');
}

// null: it is over.
function problem(text) { if (text == null) fs.unlink(DIR + '.error'); else core.write_json(DIR + '.error', { text }); }

// One question to Telegram and what comes of it: null, or { error }.
function round(f) {
	let bot = split(f.token, ':')[0], at = core.read_json(OFFSET, null);
	if (at?.bot != bot) {
		// A bot that sends its messages to an address (a webhook) answers no
		// questions. That belongs to something else, so it is left as it is.
		let r = call(f, 'getWebhookInfo', {}, 15);
		if (r.error) return r;
		if (length(r.result?.url ?? '')) return { error: SHARED };
		at = { bot, next: 0 };
		core.write_json(OFFSET, at);
	}
	let r = call(f, 'getUpdates', { offset: at.next, timeout: POLL, allowed_updates: menu_on(f) ? ['message', 'callback_query'] : ['callback_query'] }, POLL + 15);
	if (r.error) return r;
	// What is allowed may have changed while it waited.
	let was = f;
	f = push_().conf(core.cursor());
	if (f.token != was.token || f.chat != was.chat || !(active(f) || menu_on(f))) return null;
	for (let u in type(r.result) == 'array' ? r.result : []) {
		if (type(u.update_id) != 'int') continue;
		// First written down, then done: never twice.
		at.next = u.update_id + 1;
		core.write_json(OFFSET, at);
		let x = u.message, q = u.callback_query;
		// Something typed: only by the owner, in their own chat, and not from
		// before the router was off.
		if (type(x) == 'object' && menu_on(f) && type(x.from?.id) == 'int' && '' + x.from.id == f.chat && '' + (x.chat?.id ?? '') == f.chat && core.now() - (x.date ?? 0) < OLD)
			try { require('doorman.menu').text(f, x.text); } catch (e) { warn('menu: ' + e.message + '\n'); }
		if (type(q) != 'object') continue;
		let say = 'Failed';
		try { say = tap(f, q); } catch (e) { warn('buttons: ' + e.message + '\n'); }
		if (say != null) call(f, 'answerCallbackQuery', { callback_query_id: '' + q.id, text: substr(say, 0, 190) });
	}
	return null;
}

// The list Telegram shows next to the text field, for this chat only.
function list_commands(f, on) {
	let scope = { type: 'chat', chat_id: +f.chat };
	return on ? call(f, 'setMyCommands', { commands: require('doorman.menu').commands(), scope }, 15) : call(f, 'deleteMyCommands', { scope }, 15);
}

function run() {
	if (running()) return;
	core.ensure_dir(core.RUN);
	fs.writefile(PIDF, trim(fs.readlink('/proc/self') ?? ''));
	fs.unlink(DIR + '.error');
	if (push_().conf(core.cursor()).service == 'discordbot') { require('doorman.discord').run(); fs.unlink(PIDF); return; }
	let tries = 0, listed = null;
	while (true) {
		// Read again each time: it can be turned off meanwhile.
		let f = push_().conf(core.cursor());
		if (require('doorman.telegram').pending()) break;
		let menu = menu_on(f), who = f.token + ' ' + f.chat;
		if (listed && (!menu || listed.who != who)) { list_commands(listed.f, false); require('doorman.menu').forget(); listed = null; }
		if (f.service != 'telegram' || (!active(f) && !menu)) break;
		if (active(f)) tidy(f);
		if (!menu && !length(all())) break;
		if (menu && !listed && !list_commands(f, true).error) listed = { f, who };
		let bad = round(f);
		if (!bad) { if (tries) fs.unlink(DIR + '.error'); tries = 0; continue; }
		// 409: someone else asks for the same bot's messages.
		// uclient-fetch doesn't say which refusal it was.
		problem(bad.http == 409 ? SHARED : bad.http === 0 ? 'Telegram refused it: the token is wrong, or ' + SHARED : bad.error);
		sleep(WAIT[min(tries++, length(WAIT) - 1)] * 1000);
	}
	fs.unlink(PIDF);
}

return { SHARED, all, problem, possible, active, menu_on, call, act, change, stop, begin_at, nonce, offer, sent, drop, tick, run, tap, tidy, round, error: () => core.read_json(DIR + '.error', null)?.text };
