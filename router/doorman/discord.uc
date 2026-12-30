// Doorman and a Discord bot of the owner's own: the same alerts, buttons and
// menu as in Telegram (buttons.uc, menu.uc), in the private chat with the bot.
//
// Discord tells a bot about a tapped button over a connection that the bot
// keeps open (its "gateway", a WebSocket). The router opens it, so nothing is
// opened to the internet. OpenWrt's curl can't do that, so openssl's s_client
// makes the encrypted connection and checks who is on the other side, and this
// file speaks the rest. A small shell loop next to it sends the sign of life
// Discord wants, also while a speed test runs, and ends everything when this
// process is gone or Discord went silent.
//
// The rest of Doorman speaks Telegram's words (sendMessage and so on); call()
// turns them into Discord's. Only the bot's owner counts, by the number Discord
// gives them, and only in the private chat.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const API = 'https://discord.com/api/v10', HOST = 'gateway.discord.gg', PORT = 443;
const AGENT = 'DiscordBot (https://github.com/darsaliq00/doorman, 1.0)';
const OPENSSL = '/usr/bin/openssl', CURL = '/usr/bin/curl', CERTS = '/etc/ssl/certs/ca-certificates.crt';
const DIR = core.RUN + '/discord', LINK = core.RUN + '/discord.link', CALL = core.RUN + '/discord.call';
const PHOTO = '/usr/share/doorman/bot.jpg';
const KEEP = 900;
// A new session counts, and Discord allows 1000 a day.
const WAIT = [2, 5, 15, 30, 60, 120, 300];
const ROWS = 5, EACH = 5;                      // buttons under one message
const EPHEMERAL = 64, SILENT = 4096;
const LONG = 'This bot belongs to one router and answers only its owner. It sends alerts, and with the menu turned on it shows who is online, tests the connection and more. Made with Doorman, a free app for OpenWrt routers.';
// What Discord says when it closes the connection, and trying again won't help.
const NEVER = { '4004': 'Discord refused the token: copy it again from the Developer Portal', '4010': 'Discord refused the connection', '4011': 'this bot is in too many servers',
	'4012': 'Discord wants a newer Doorman', '4013': 'Discord refused the connection', '4014': 'Discord refused the connection' };

let bot = () => require('doorman.buttons'), push_ = () => require('doorman.push'), menu = () => require('doorman.menu');

// What has to be installed first for buttons and the menu.
function missing() {
	let out = [];
	if (!fs.stat(CURL)) push(out, 'curl');
	if (!fs.stat(OPENSSL)) push(out, 'openssl-util');
	return out;
}

// Discord's numbers come as text. They fit in a number here, to the last digit.
function id(s) { return match('' + (s ?? ''), /^[1-9][0-9]{14,18}$/s) ? +s : null; }

// --- Requests ---

// { ok, result } or { error, stop, http, code }. login: false for addresses that carry their own.
let mine = null;
function rest(f, verb, where, body, seconds, login) {
	mine ??= CALL + '.' + trim(fs.readlink('/proc/self') ?? '0');
	for (let again = 0; ; again++) {
		let line = core.sh(push_().command({ url: API + where, verb, body, agent: AGENT, login: login === false ? null : 'Bot ' + f.token }, mine, seconds ?? 12));
		let answer = core.parse_json(fs.readfile(mine + '.out') ?? '', null), http = +(match(line ?? '', /http=([0-9]+)/)?.[1] ?? 0);
		let bad = push_().outcome({ service: 'discordbot' }, line, mine), wait = type(answer) == 'object' ? +(answer.retry_after ?? 99) : 99;
		if (http == 429 && !again && wait <= 5) { sleep(int(wait * 1000) + 200); continue; }
		if (!bad) return { ok: true, result: answer };
		// http only for a refusal, as from Telegram: then something else may work.
		return { error: bad.error, stop: bad.stop, ...(http >= 400 && http < 429 ? { http } : {}), code: type(answer) == 'object' ? answer.code : null };
	}
}

// --- Messages ---

// Device names may hold what Discord reads as bold, a link or a mention.
function plain(t) { return replace(t, /[\\*_~`|<>\[#]/g, (c) => '\\' + c); }

function card(text, urgent) {
	let l = split(menu().clean(text, 3000), '\n'), first = trim(shift(l) ?? ''), all = plain(join('\n', l));
	return { embeds: [{ description: menu().clean((length(first) ? '**' + plain(first) + '**\n' : '') + all, 4000), color: urgent ? 0xE5484D : 0x3B82F6 }], allowed_mentions: { parse: [] } };
}

// Telegram's rows of buttons as Discord's: at most five rows, so short rows are
// put together, the shortest neighbours first.
function rows(markup) {
	let out = filter(map(markup?.inline_keyboard ?? [], (r) => map(r, (b) => ({ type: 2, label: menu().clean(b.text, 80), custom_id: b.callback_data,
		style: index(b.text, '✅') == 0 ? 3 : b.text == '🚫 Block' ? 4 : 2 }))), (r) => length(r) > 0);
	while (length(out) > ROWS) {
		let best = null;
		for (let i = 0; i + 1 < length(out); i++) {
			let n = length(out[i]) + length(out[i + 1]);
			if (n <= EACH && (best == null || n < length(out[best]) + length(out[best + 1]))) best = i;
		}
		if (best == null) {
			let all = [];
			for (let r in out) push(all, ...r);
			out = [];
			for (let i = 0; i < length(all) && i < ROWS * EACH; i += EACH) push(out, slice(all, i, i + EACH));
			break;
		}
		splice(out, best, 2, [...out[best], ...out[best + 1]]);
	}
	return map(out, (r) => ({ type: 1, components: r }));
}

function message(b, urgent) { return { ...card(b.text, urgent), components: rows(b.reply_markup), ...(b.disable_notification ? { flags: SILENT } : {}) }; }

// Discord's answer as Telegram's.
function shape(m) { return { ok: true, result: { message_id: id(type(m) == 'object' ? m.id : null) } }; }

// An alert for push.uc to send. keys_: the buttons, as for Telegram.
function alert(f, text, urgent, keys_, silent) {
	return { url: API + '/channels/' + f.dm + '/messages', login: 'Bot ' + f.token, agent: AGENT, body: message({ text, reply_markup: keys_, disable_notification: silent }, urgent) };
}

// The interaction being answered: { app, token, typed }. typed: its first answer
// has a place already, where Discord shows "thinking".
let now_ = null;

function commands(f, on) {
	let me = rest(f, 'GET', '/applications/@me');
	if (me.error) return me;
	let app = id(me.result?.id), where = '/applications/' + app + '/commands';
	if (!app) return { error: 'Discord gave an odd answer' };
	// Discord tells about buttons either here or at an address, not both.
	if (length(me.result.interactions_endpoint_url ?? '')) return { error: bot().SHARED };
	let have = rest(f, 'GET', where);
	if (have.error) return have;
	let ours = menu().commands(), names = map(ours, (c) => c.name ?? c.command), list = type(have.result) == 'array' ? have.result : [];
	if (length(filter(list, (c) => !(c.name in names)))) return { error: bot().SHARED };
	let line = (c) => (c.name ?? c.command) + ' ' + c.description, there = map(list, line);
	if (on ? length(list) == length(ours) && !length(filter(ours, (c) => !(line(c) in there))) : !length(list)) return { ok: true };
	// Only in the private chat with the bot (context 1).
	return rest(f, 'PUT', where, on ? map(ours, (c) => ({ name: c.command, type: 1, description: c.description, contexts: [1], integration_types: [0],
		...(c.command == 'block' ? { options: [{ type: 3, name: 'site', description: 'For example example.com', required: false, max_length: 253 }] } : {}) })) : []);
}

// What buttons.uc and menu.uc ask for, in Telegram's words.
function call(f, method, b, seconds) {
	let r, chat = '/channels/' + f.dm + '/messages';
	switch (method) {
	case 'sendMessage':
		if (now_?.typed) {
			now_.typed = false;
			r = rest(f, 'PATCH', sprintf('/webhooks/%s/%s/messages/@original', now_.app, now_.token), message(b), seconds, false);
			if (r.ok) return shape(r.result);
		}
		r = rest(f, 'POST', chat, message(b), seconds);
		break;
	case 'editMessageText': r = rest(f, 'PATCH', chat + '/' + b.message_id, message(b), seconds); break;
	case 'editMessageReplyMarkup': r = rest(f, 'PATCH', chat + '/' + b.message_id, { components: rows(b.reply_markup) }, seconds); break;
	// Discord was told already that the tap arrived. Words are seen by nobody else.
	case 'answerCallbackQuery':
		if (!length(b.text ?? '') || !now_) return { ok: true };
		return rest(f, 'POST', sprintf('/webhooks/%s/%s', now_.app, now_.token), { content: menu().clean(plain(b.text), 1000), flags: EPHEMERAL, allowed_mentions: { parse: [] } }, seconds, false);
	case 'setMyCommands': return commands(f, true);
	case 'deleteMyCommands': return commands(f, false);
	default: return { error: 'not known to Discord' };
	}
	return r.ok ? shape(r.result) : r;
}

// The private chat with this person. Needs a server that both are in.
function open(f) {
	let r = rest(f, 'POST', '/users/@me/channels', { recipient_id: f.chat });
	if (r.error) return r;
	return id(r.result?.id) && r.result.type == 1 ? { ok: true, dm: '' + r.result.id } : { error: 'Discord gave an odd answer' };
}

// --- Setting it up ---

function pending() {
	let l = core.read_json(LINK, null);
	if (type(l) != 'object') return null;
	if (l.until > core.mono()) return l;
	fs.unlink(LINK);
	return null;
}

// token: the token alone, or text with the token in it.
function begin(b) {
	let need = missing();
	if (length(need)) return { error: 'install this on the router first: ' + join(', ', need) };
	let m = match('' + (b.token ?? ''), /([A-Za-z0-9_-]{18,40}\.[A-Za-z0-9_-]{4,12}\.[A-Za-z0-9_-]{20,90})/);
	if (!m) return { error: 'no bot token in that text. It has two dots in it and comes from the page Bot in the Developer Portal' };
	let f = { service: 'discordbot', token: m[1] }, me = rest(f, 'GET', '/applications/@me');
	if (me.error) return { error: me.http ? 'Discord does not know this token: reset it on the page Bot and copy the new one' : me.error };
	let app = me.result, who = id(app?.owner?.id);
	if (!id(app?.id) || !who) return { error: 'Discord gave an odd answer' };
	if (app.team) return { error: 'this bot belongs to a team. Make one of your own, so it is clear who may use it' };
	if (length(app.interactions_endpoint_url ?? '')) return { error: bot().SHARED };
	let have = rest(f, 'GET', '/applications/' + app.id + '/commands'), names = map(menu().commands(), (c) => c.command);
	if (have.error) return { error: have.error };
	if (length(filter(type(have.result) == 'array' ? have.result : [], (c) => !(c.name in names)))) return { error: bot().SHARED };
	let l = { token: m[1], chat: '' + who, bot: menu().clean(app.bot?.username ?? app.name, 40), name: menu().clean(app.owner.global_name ?? app.owner.username, 40),
		until: core.mono() + KEEP, buttons: !!b.buttons, menu: !!b.menu };
	core.ensure_dir(core.RUN);
	fs.writefile(LINK, '');
	fs.chmod(LINK, 0600);
	core.write_json(LINK, l);
	fs.chmod(LINK, 0600);
	// Into a server of theirs, without any rights there: that opens the private chat.
	return { ok: true, bot: l.bot, name: l.name, link: sprintf('https://discord.com/oauth2/authorize?client_id=%s&scope=bot+applications.commands&permissions=0&integration_type=0', app.id) };
}

// Is it in a server, and can it write to its owner? The app asks until it says done.
function check() {
	let l = pending();
	if (!l) return { error: 'this took too long: start again' };
	let f = { service: 'discordbot', token: l.token, chat: l.chat }, wait = (hint) => { sleep(3000); return { waiting: true, hint: hint ?? null }; };
	let in_ = rest(f, 'GET', '/users/@me/guilds?limit=1');
	if (in_.error) return in_.http == 401 ? { error: in_.error } : wait();
	if (!length(type(in_.result) == 'array' ? in_.result : [])) return wait();
	let r = open(f);
	if (r.ok) {
		f.dm = r.dm;
		r = rest(f, 'POST', '/channels/' + f.dm + '/messages', card('✅ Connected\n' + (l.menu ? 'Type /menu here to see the buttons.' : 'Alerts from your router arrive here.')));
	}
	if (r.error) return wait(r.http == 403 ? 'the bot can\'t write to you yet. Be in the same server as the bot, and allow direct messages from members of that server' : null);
	// Cancelled or started over meanwhile.
	if (pending()?.token != l.token) return { error: 'this was cancelled' };
	let s = push_().set({ service: 'discordbot', token: l.token, chat: l.chat, dm: f.dm, on: true, buttons: l.buttons, menu: l.menu });
	if (s.error) return s;
	fs.unlink(LINK);
	return { done: true, bot: l.bot, name: l.name };
}

function cancel() { fs.unlink(LINK); return { ok: true }; }

// The picture and the words.
function look() {
	let f = push_().conf(core.cursor());
	if (f.service != 'discordbot' || !length(f.token)) return { error: 'pick the Discord bot first' };
	let words = rest(f, 'PATCH', '/applications/@me', { description: LONG });
	if (words.error) return { error: words.error };
	let jpg = fs.readfile(PHOTO);
	if (!length(jpg ?? '')) return { ok: true, photo: false };
	let r = rest(f, 'PATCH', '/users/@me', { avatar: 'data:image/jpeg;base64,' + b64enc(jpg) }, 40);
	return r.error ? { ok: true, photo: false, why: r.error } : { ok: true, photo: true };
}

// --- The connection ---

function random(n) { let h = fs.open('/dev/urandom', 'r'), d = h.read(n); h.close(); return d; }

// A piece of the WebSocket: what a client sends is always masked.
function pack(op, data) {
	let n = length(data), out = [chr(0x80 | op)], mask = random(4);
	if (n < 126) push(out, chr(0x80 | n)); else push(out, chr(0x80 | 126), chr(n >> 8), chr(n & 255));
	push(out, mask);
	for (let i = 0; i < n; i++) push(out, chr(ord(data, i) ^ ord(mask, i % 4)));
	return join('', out);
}

// The next message: { text }, { close: code }, or null when the connection is gone.
function next(h, send) {
	let text = '';
	while (true) {
		let b = h.read(2);
		if (length(b ?? '') != 2) return null;
		let a = ord(b, 0), n = ord(b, 1), op = a & 15, more = n == 126 ? 2 : n == 127 ? 8 : 0;
		if (more) {
			b = h.read(more);
			if (length(b ?? '') != more) return null;
			n = 0;
			for (let i = 0; i < more; i++) n = n * 256 + ord(b, i);
		}
		if (n < 0 || n > 4194304 || length(text) > 4194304) return null;
		let d = n ? h.read(n) : '';
		if (length(d ?? '') != n) return null;
		if (op == 8) return { close: n >= 2 ? ord(d, 0) * 256 + ord(d, 1) : 0 };
		if (op == 9) { send(pack(10, substr(d, 0, 125))); continue; }
		if (op > 2) continue;
		text += d;
		if (a & 128) return { text };
	}
}

// Somebody tapped a button or typed a command. Discord wants to hear within 3
// seconds that it arrived, so that comes first; without it nothing is done.
function interaction(d) {
	let f = push_().conf(core.cursor()), app = id(d.application_id), iid = id(d.id), user = id((d.user ?? d.member?.user)?.id), token = '' + (d.token ?? '');
	if (f.service != 'discordbot' || !app || !iid || length(token) > 400 || !match(token, /^[A-Za-z0-9_-]+$/s)) return;
	let answer = (b) => rest(f, 'POST', sprintf('/interactions/%d/%s/callback', iid, token), b, 6, false);
	let no = (words) => answer({ type: 4, data: { content: words, flags: EPHEMERAL } });
	if ('' + (user ?? '') != f.chat || '' + (d.channel_id ?? '') != f.dm) { no('You may not do this'); return; }
	if (d.type == 3) {
		if (answer({ type: 6 }).error) return;
		now_ = { app, token };
		let say = 'Failed', q = { id: d.id, from: { id: user }, message: { message_id: id(d.message?.id), chat: { id: user } }, data: d.data?.custom_id };
		try { say = bot().tap(f, q); } catch (e) { warn('discord: ' + e.message + '\n'); }
		if (say != null) call(f, 'answerCallbackQuery', { text: say });
	}
	else if (d.type == 2) {
		if (!bot().menu_on(f)) { no('The menu is turned off in the Doorman app'); return; }
		if (answer({ type: 5 }).error) return;
		now_ = { app, token, typed: true };
		let site = filter(type(d.data?.options) == 'array' ? d.data.options : [], (o) => o.name == 'site')[0]?.value;
		try { menu().text(f, '/' + (d.data?.name ?? '') + (type(site) == 'string' ? ' ' + site : '')); } catch (e) { warn('discord: ' + e.message + '\n'); }
		// Never leave "thinking" behind.
		if (now_?.typed) call(f, 'sendMessage', { text: 'Failed' });
	}
	now_ = null;
}

// Is there a reason to be connected?
function wanted(f) { return f.service == 'discordbot' && (bot().menu_on(f) || (bot().active(f) && length(bot().all()) > 0)); }
function same(a, b) { return a.token == b.token && a.chat == b.chat && a.dm == b.dm; }

// One connection, for as long as it lasts. ses: { id, seq, host } of the session,
// to go on where it stopped. Returns { error, never, worked }; error is null
// when Discord only wanted a new connection or there is nothing left to do.
function serve(f, ses) {
	let d = DIR + '/' + bot().nonce(), me = trim(fs.readlink('/proc/self') ?? ''), host = ses.host ?? HOST, q = core.shq;
	core.ensure_dir(DIR);
	fs.chmod(DIR, 0700);
	core.ensure_dir(d);
	if (system(sprintf('cd %s && mkfifo in out', q(d))) != 0) { system('rm -rf ' + q(d)); return { error: 'the router could not start the connection' }; }
	system(sprintf('cd %s && { ( exec %s s_client -connect %s:%d -servername %s -verify_hostname %s -verify_return_error -CAfile %s -quiet <>in >out 2>err ) & echo $! > ssl; } </dev/null >/dev/null 2>&1',
		q(d), OPENSSL, host, PORT, host, host, CERTS));
	// Every 5 seconds: is the process there, is it time for a sign of life, and did
	// Discord answer the last one? hello: seconds between them, busy: not listening now.
	fs.writefile(d + '/guard', 'S=$(cat ssl); n=0\nwhile sleep 5 && kill -0 ' + me + ' 2>/dev/null && kill -0 $S 2>/dev/null; do\n\tn=$((n + 5))\n' +
		'\tif [ ! -e hello ]; then [ $n -lt 30 ] && continue; break; fi\n\t[ $n -ge $(cat hello) ] || continue\n\tn=0\n' +
		'\tif [ -e sent ] && [ ! -e ack ] && [ ! -e busy ]; then break; fi\n\trm -f ack; : > sent; cat beat 1<>in\ndone\nkill $S 2>/dev/null\nkill -0 ' + me + ' 2>/dev/null || rm -rf ' + q(d) + '\n');
	system(sprintf('cd %s && sh ./guard </dev/null >/dev/null 2>&1 &', q(d)));

	let send = (data) => { fs.writefile(d + '/frame', data); system(sprintf('cd %s && cat frame 1<>in; rm -f frame', q(d))); };
	let say = (x) => send(pack(1, sprintf('%J', x)));
	let beat = () => { fs.writefile(d + '/beat.new', pack(1, sprintf('%J', { op: 1, d: ses.seq ?? null }))); fs.rename(d + '/beat.new', d + '/beat'); };
	let h = fs.open(d + '/out', 'r'), r = { error: 'Discord could not be reached', worked: false }, x;
	send(sprintf('GET /?v=10&encoding=json HTTP/1.1\r\nHost: %s\r\nUser-Agent: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n', host, AGENT, b64enc(random(16))));
	let first = h.read('line'), good = !!match(first ?? '', /^HTTP\/1\.1 101 /);
	for (let l = first; length(l ?? '') && l != '\r\n';) l = h.read('line');
	while (good && (x = next(h, send))) {
		if (x.close != null) {
			r.error = NEVER['' + x.close] ?? null;
			r.never = !!r.error;
			// These end the session too.
			if (x.close in [1000, 1001, 4003, 4007, 4009] || r.never) { ses.id = null; ses.host = null; }
			break;
		}
		let m = core.parse_json(x.text, null);
		if (type(m) != 'object') continue;
		if (type(m.s) == 'int') { ses.seq = m.s; beat(); }
		if (m.op == 10) {
			if (!ses.id) ses.seq = null;
			beat();
			fs.writefile(d + '/hello', '' + min(120, max(5, int((m.d?.heartbeat_interval ?? 41250) / 1000) - 6)));
			say(ses.id ? { op: 6, d: { token: f.token, session_id: ses.id, seq: ses.seq } }
				: { op: 2, d: { token: f.token, intents: 0, properties: { os: 'linux', browser: 'doorman', device: 'doorman' } } });
		}
		else if (m.op == 1) say({ op: 1, d: ses.seq ?? null });
		else if (m.op == 7) { r.error = null; break; }
		else if (m.op == 9) { if (!m.d) { ses.id = null; ses.host = null; } r.error = null; sleep(2000); break; }
		else if (m.op == 0 && m.t in ['READY', 'RESUMED']) {
			if (m.t == 'READY') {
				ses.id = m.d?.session_id;
				ses.host = match(m.d?.resume_gateway_url ?? '', /^wss:\/\/([a-z0-9.-]+\.discord\.gg)\/?$/s)?.[1];
			}
			r.worked = true;
			r.error = null;
			bot().problem(null);
		}
		else if (m.op == 0 && m.t == 'INTERACTION_CREATE' && type(m.d) == 'object') {
			fs.writefile(d + '/busy', '');
			try { interaction(m.d); } catch (e) { warn('discord: ' + e.message + '\n'); }
			now_ = null;
			fs.writefile(d + '/ack', '');
			fs.unlink(d + '/busy');
		}
		// The answer to the sign of life, every 40 seconds: a good moment to look
		// whether it was turned off meanwhile, and which buttons are over.
		if (m.op == 11) {
			fs.writefile(d + '/ack', '');
			let g = push_().conf(core.cursor());
			if (same(f, g) && bot().active(g)) bot().tidy(g);
			if (!wanted(g) || !same(f, g)) { r.error = null; r.over = true; break; }
		}
	}
	if (r.error && !r.never) {
		let e = fs.readfile(d + '/err', 2000) ?? '';
		if (match(e, /verify error/)) r.error = match(e, /not yet valid|expired/) ? 'the router\'s clock is wrong, so it can\'t check Discord\'s certificate' : 'Discord\'s certificate could not be checked';
	}
	system(sprintf('kill $(cat %s) 2>/dev/null', q(d + '/ssl')));
	h.close();
	system('rm -rf ' + q(d));
	return r;
}

// The process, started by buttons.uc.
function run() {
	let ses = {}, tries = 0, listed = null;
	while (true) {
		let f = push_().conf(core.cursor());
		if (listed && (!same(listed, f) || !bot().menu_on(f) || f.service != 'discordbot')) { commands(listed, false); menu().forget(); listed = null; ses = {}; }
		if (f.service == 'discordbot' && bot().active(f)) bot().tidy(f);
		if (!wanted(f)) break;
		let need = missing(), r = length(need) ? { error: 'install this on the router first: ' + join(', ', need) } : null;
		if (!r && bot().menu_on(f) && !listed) {
			r = commands(f, true);
			if (r.ok) { listed = f; r = null; }
		}
		r ??= serve(f, ses);
		if (r.worked || r.over) tries = 0;
		if (r.over) continue;
		if (r.error) bot().problem(r.error);
		sleep((r.never || r.stop ? 300 : WAIT[min(tries++, length(WAIT) - 1)]) * 1000);
	}
}

return { missing, call, open, alert, shape, rows, card, pack, next, interaction, commands, begin, check, cancel, look, pending, run };
