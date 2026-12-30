// Doorman menu in Telegram: /menu shows buttons to look at the router and to
// do the small things of the app. buttons.uc talks to Telegram and has checked
// who is tapping before anything here runs.
//
// A button carries only the number of its screen and its place on it
// ("m:<number>:<place>"). What it does is written down in a file in RAM, one
// per screen, and is looked up in ACTIONS: nothing that Telegram sends is ever
// used as a name, an address or a command. Each screen works once, then the
// next one takes its place in the same message.
//
// What cuts people off (reconnect, restart) has its own switch (big), and a
// second button that only works for a minute.
//
// What children do online is never shown here, as with alerts (push.uc).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = core.RUN + '/menu';
const KEEP = 86400, SURE = 60, MAX = 30;       // how long a screen works, and how many are kept
const PAGE = 10;

let bot = () => require('doorman.buttons'), dev = () => require('doorman.devices');

// --- Words ---

// Cut without breaking a letter in two, and without what isn't proper UTF-8:
// devices choose their own names, and Telegram refuses the whole message.
function clean(s, n) {
	let out = '';
	s = '' + (s ?? '');
	for (let i = 0; i < length(s);) {
		let b = ord(s, i), k = b < 0x80 ? 1 : b >= 0xc2 && b < 0xe0 ? 2 : b >= 0xe0 && b < 0xf0 ? 3 : b >= 0xf0 && b < 0xf5 ? 4 : 0;
		let good = k > 0 && i + k <= length(s) && (k > 1 || (b >= 32 && b != 127) || b == 10);
		for (let j = 1; good && j < k; j++) { let x = ord(s, i + j); if (x < 0x80 || x > 0xbf) good = false; }
		// Halves of a pair, and longer than needed.
		if (good && k == 3 && ((b == 0xe0 && ord(s, i + 1) < 0xa0) || (b == 0xed && ord(s, i + 1) > 0x9f))) good = false;
		if (good && k == 4 && ((b == 0xf0 && ord(s, i + 1) < 0x90) || (b == 0xf4 && ord(s, i + 1) > 0x8f))) good = false;
		if (!good) { i++; continue; }
		if (length(out) + k > n) break;
		out += substr(s, i, k);
		i += k;
	}
	return out;
}

function name(d) { return clean(replace(d.name || d.hostname || d.said?.name || d.mac, /[[:cntrl:]]/g, ' '), 30) || d.mac; }
function bytes(b) {
	b ??= 0;
	return b >= 1073741824 ? sprintf('%.1f GB', b / 1073741824.0) : b >= 1048576 ? sprintf('%d MB', int(b / 1048576)) : sprintf('%d KB', int(b / 1024));
}
function bits(b) { b ??= 0; return b >= 1000000 ? sprintf('%.1f Mbit/s', b / 1000000.0) : sprintf('%d kbit/s', int(b / 1000)); }
function span(s) {
	s = int(s ?? 0);
	return s < 60 ? s + ' s' : s < 3600 ? int((s + 30) / 60) + ' min' : s < 86400 ? sprintf('%d h %d min', int(s / 3600), int(s % 3600 / 60)) : sprintf('%d d %d h', int(s / 86400), int(s % 86400 / 3600));
}
function clock(t) {
	let x = localtime(t), n = localtime(), hm = sprintf('%02d:%02d', x.hour, x.min);
	return x.yday == n.yday && x.year == n.year ? hm : sprintf('%d/%d %s', x.mday, x.mon, hm);
}

// --- Screens ---

function path(n) { return DIR + '/' + n; }

function screens() { return filter(fs.lsdir(DIR) ?? [], (n) => !!match(n, /^[0-9a-f]{12}$/s)); }

function prune() {
	let now = core.mono(), left = [];
	for (let n in screens()) {
		let s = core.read_json(path(n), null);
		if (type(s) != 'object' || s.until <= now) fs.unlink(path(n)); else push(left, { n, until: s.made });
	}
	sort(left, (a, b) => a.until - b.until);
	for (let i = 0; i < length(left) - MAX; i++) fs.unlink(path(left[i].n));
}

// Writes a screen down. s: { text, rows: [ [ [label, action, argument], … ], … ], sure }.
function keys_for(f, s) {
	let n = bot().nonce(), items = [], rows = [];
	for (let r in s.rows ?? []) {
		if (!length(r)) continue;
		push(rows, map(r, (b) => { push(items, { do: b[1], arg: b[2] ?? null }); return { text: b[0], callback_data: sprintf('m:%s:%d', n, length(items) - 1) }; }));
	}
	if (length(items)) {
		core.ensure_dir(DIR);
		fs.chmod(DIR, 0700);
		prune();
		core.write_json(path(n), { chat: f.chat, made: core.mono(), until: core.mono() + (s.sure ? SURE : KEEP), items });
	}
	return { inline_keyboard: rows };
}

// In place of the message with this number, or as a new one. Returns Telegram's answer.
function show(f, message, s) {
	let b = { chat_id: f.chat, text: clean(s.text, 3500), disable_web_page_preview: true, reply_markup: keys_for(f, s) };
	if (message) {
		let r = bot().call(f, 'editMessageText', { ...b, message_id: message });
		// Deleted, or too old to change: a new one. Not when Telegram can't be reached.
		if (!r.error || !(r.http >= 400 || r.http === 0)) return r;
	}
	return bot().call(f, 'sendMessage', b);
}

const BACK = ['‹ Menu', 'home'];

// --- Looking ---

function waiting() { return filter(dev().all(), (d) => d.state == 'pending'); }

function home(f) {
	let wan = require('doorman.system').wan_status(), list = dev().list(), wait = length(filter(list, (d) => d.state == 'pending'));
	let quiet = f.quiet > core.now();
	return {
		text: sprintf('🏠 %s\n%s · %d online%s%s', clean(require('doorman.users').router_name(), 40), wan.up ? 'Internet works' : 'No internet',
			length(filter(list, (d) => d.online)), wait ? sprintf(' · %d waiting', wait) : '', quiet ? '\n🔕 Alerts without sound until ' + clock(f.quiet) : ''),
		rows: [
			wait ? [[sprintf('🆕 Waiting devices (%d)', wait), 'waiting']] : [],
			[['📊 Status', 'status'], ['📱 Devices', 'devices', { page: 0 }]],
			[['📶 Ping', 'ping'], ['🚀 Speed test', 'speed']],
			[['📈 Data used', 'data'], ['⚡ Outages', 'outages']],
			[['🩺 Health check', 'health'], ['🔓 Open ports', 'ports']],
			[['🛜 Guest WiFi', 'guest'], ['🎮 Game mode', 'game']],
			[['⏱ Extra time', 'extra'], ['🔎 Find a device', 'find', { page: 0 }]],
			[['💻 Wake a PC', 'wake_list', { page: 0 }], ['🔕 Quiet alerts', 'quiet']],
			f.big ? [['🔁 Restart…', 'restart']] : [],
		],
	};
}

function status() {
	let s = require('doorman.status').status({ role: 'owner', perms: [] }, false), m = s.memory ?? {}, w = s.wan ?? {};
	let lines = [clean(s.model, 60), clean(s.firmware, 60), '', w.up ? 'Internet: works for ' + span(w.uptime) : 'Internet: down', 'Router on for ' + span(s.uptime)];
	if (s.temperature != null) push(lines, sprintf('Temperature: %d °C', s.temperature));
	if (s.cpu != null) push(lines, sprintf('Processor: %d%%', s.cpu));
	if (m.total > 0) push(lines, sprintf('Memory: %d of %d MB free', int(m.available / 1048576), int(m.total / 1048576)));
	if (s.storage?.total > 0) push(lines, sprintf('Storage: %d of %d MB free', int(s.storage.free / 1048576), int(s.storage.total / 1048576)));
	push(lines, '');
	for (let p in s.problems ?? []) push(lines, (p.level == 'bad' ? '🔴 ' : '🟡 ') + clean(p.title, 100));
	if (!length(s.problems ?? [])) push(lines, '✅ No problems');
	return { text: join('\n', lines), rows: [[['🔄 Again', 'status'], BACK]] };
}

function speeds() {
	let r = dev().speed();
	if (r.interval > 0.5 && r.interval < 30) return r.bps;
	sleep(2000);
	return dev().speed().bps;
}

// Buttons for a list of devices, two in a row, with pages.
function pages(list, page, what, where) {
	let rows = [], last = max(0, int((length(list) - 1) / PAGE)), now = slice(list, page * PAGE, (page + 1) * PAGE);
	for (let i = 0; i < length(now); i += 2) push(rows, map(slice(now, i, i + 2), (d) => [name(d), what, { mac: d.mac }]));
	let turn = [];
	if (page > 0) push(turn, ['‹ Back', where, { page: page - 1 }]);
	if (page < last) push(turn, ['More ›', where, { page: page + 1 }]);
	push(rows, turn, [BACK]);
	return { rows, now };
}

function devices(f, a) {
	let bps = speeds(), rate = (d) => (bps[d.mac]?.down ?? 0) + (bps[d.mac]?.up ?? 0);
	let on = sort(filter(dev().list(), (d) => d.online), (a, b) => rate(b) - rate(a) || (lc(name(a)) < lc(name(b)) ? -1 : 1));
	let p = pages(on, a.page ?? 0, 'device', 'devices');
	return {
		text: sprintf('📱 %d online\n\n%s', length(on), join('\n', map(p.now, (d) => sprintf('%s%s%s', name(d), d.state == 'pending' ? ' (waiting)' : d.paused_now ? ' (paused)' : '',
			rate(d) > 2000 ? sprintf('  ↓ %s ↑ %s', bits(bps[d.mac]?.down), bits(bps[d.mac]?.up)) : '')))),
		rows: p.rows,
	};
}

function find(f, a) {
	let all = sort(dev().list(), (a, b) => (b.online ? 1 : 0) - (a.online ? 1 : 0) || b.last_seen - a.last_seen);
	let p = pages(all, a.page ?? 0, 'device', 'find');
	return { text: '🔎 Every device, the last seen first\n\n' + join('\n', map(p.now, (d) => name(d) + ': ' + (d.online ? 'online' : d.last_seen ? clock(d.last_seen) : 'never seen'))), rows: p.rows };
}

function get(mac) { return filter(dev().list(), (d) => d.mac == mac)[0]; }

// Which WiFi it is on, and how well it hears it.
function air(mac) {
	for (let n in require('doorman.wifi').networks(false)) for (let c in n.clients ?? [])
		if (lc(c.mac ?? '') == mac) return { ssid: n.ssid, signal: c.signal };
	return null;
}

function device(f, a, said) {
	let d = get(a.mac);
	if (!d) return { text: 'This device is no longer in the list.', rows: [[BACK]] };
	let lines = [name(d)], w = d.online ? air(d.mac) : null, day = require('doorman.limits').today(), m = { mac: d.mac };
	push(lines, d.online ? 'Online now' : d.last_seen ? 'Last seen ' + clock(d.last_seen) : 'Never seen');
	if (w) push(lines, sprintf('On WiFi "%s"%s', clean(w.ssid, 32), w.signal ? sprintf(', signal %d dBm (%s)', w.signal, w.signal > -60 ? 'very near' : w.signal > -70 ? 'good' : 'far away') : ''));
	else if (d.online) push(lines, 'By cable, or through another access point');
	if (d.ip) push(lines, d.ip);
	push(lines, d.mac);
	if (day.available) push(lines, 'Today: ' + bytes(day.devices[d.mac] ?? 0));
	if (d.state == 'pending') push(lines, '', '🆕 It waits for your answer');
	if (d.state == 'blocked') push(lines, '', '🚫 Blocked');
	if (d.state == 'approved' && d.allow_until > 0) push(lines, '', 'Allowed until ' + clock(d.allow_until));
	if (d.state == 'approved' && d.paused_now) push(lines, '', '⏸ ' + (d.paused ? d.pause_until > core.now() ? 'Paused until ' + clock(d.pause_until) : 'Paused' : 'Paused by a schedule or its family profile'));
	if (said) push(lines, '', said);
	let rows = [];
	if (d.state != 'approved') push(rows, [['✅ Approve', 'approve', m], ['⏳ 24 hours', 'approve', { ...m, hours: 24 }], ...(d.state == 'pending' ? [['🚫 Block', 'block', m]] : [])]);
	else if (d.paused) push(rows, [['▶️ Resume', 'resume', m]]);
	else push(rows, [['⏸ 30 min', 'pause', { ...m, minutes: 30 }], ['⏸ 1 hour', 'pause', { ...m, minutes: 60 }], ['⏸ Until I resume', 'pause', m]]);
	if (!d.online) push(rows, [['💻 Wake it', 'wake', m]]);
	push(rows, [['🔄 Again', 'device', m], BACK]);
	return { text: join('\n', lines), rows };
}

function waiting_list() {
	let w = waiting();
	if (!length(w)) return { text: 'No device is waiting.', rows: [[BACK]] };
	return { text: sprintf('🆕 %d waiting for your answer', length(w)), rows: [...map(slice(w, 0, 20), (d) => [[name(d), 'device', { mac: d.mac }]]), [BACK]] };
}

function data() {
	let h = require('doorman.history').get(null, 30), today = require('doorman.limits').today();
	if (!h.available) return { text: h.small ? 'Not counted: this router is in small-router mode.' : 'Not counted: nlbwmon is missing. The Doorman app can install it.', rows: [[BACK]] };
	let names = {}; for (let d in dev().all()) names[d.mac] = name(d);
	let top = (l) => join('\n', map(slice(l ?? [], 0, 5), (x) => sprintf('  %s: %s', names[x.mac] ?? x.mac, bytes(x.down + x.up)))), sum = 0;
	for (let x in h.days) sum += x.down + x.up;
	return { text: sprintf('📈 Today: %s\n%s\n\nLast 30 days: %s\n%s', bytes(today.total), top(h.top_today), bytes(sum), top(h.top_month)), rows: [[['🔄 Again', 'data'], BACK]] };
}

function outages() {
	let o = require('doorman.outages').list();
	if (!o.on) return { text: 'The outage log is off. You can turn it on in the Doorman app.', rows: [[BACK]] };
	let why = { off: 'router was off', line: 'line down', internet: 'no internet behind the line' };
	let sum = (t) => t.count ? sprintf('%d, together %s', t.count, span(t.seconds)) : 'none';
	return {
		text: sprintf('⚡ %s\n\nLast 7 days: %s\nLast 30 days: %s\n\n%s', o.current ? 'Down now, since ' + clock(o.current.start) : 'Internet works now', sum(o.week), sum(o.month),
			join('\n', map(slice(o.entries, 0, 6), (e) => sprintf('%s: %s (%s)', clock(e.start), span(e.end - e.start), why[e.cause] ?? 'no internet')))),
		rows: [[['🔄 Again', 'outages'], BACK]],
	};
}

function ping(f, a, busy) {
	busy('📶 Testing. This takes a few seconds.');
	let p;
	for (let t in core.PING_TARGETS) { p = require('doorman.diag').ping(t, 8); if (p.loss < 100) break; }
	return {
		text: p?.avg == null ? '📶 No answer from the internet.' : sprintf('📶 Ping %.1f ms\nBest %.1f, worst %.1f ms\nLost: %d%%\n\n%s', p.avg, p.min, p.max, p.loss,
			p.loss > 5 ? '🔴 Too much gets lost' : p.avg > 100 ? '🟡 Slow for calls and games' : '✅ Good for calls and games'),
		rows: [[['🔄 Again', 'ping'], BACK]],
	};
}

function speed() {
	return { text: '🚀 Test the speed?\n\nIt uses about 33 MB and takes up to a minute.' + (core.small() ? ' This router is small: the result may be lower than your line.' : ''), rows: [[['Start', 'speed_go'], BACK]] };
}

function speed_go(f, a, busy) {
	busy('🚀 Testing. This takes up to a minute.');
	let r = bot().act('speedtest', { force: true }, () => require('doorman.diag').speedtest(true));
	if (r.error || !r.down_bps) return { text: '🚀 The test did not work: ' + clean(r.error ?? 'no answer from the test server', 200), rows: [[['🔄 Again', 'speed_go'], BACK]] };
	return {
		text: sprintf('🚀 Download %s\nUpload %s\nPing %s', bits(r.down_bps), r.up_bps ? bits(r.up_bps) : r.upload_needs ? 'not measured (curl is missing)' : 'not measured', r.ping_ms != null ? sprintf('%.0f ms', r.ping_ms) : 'no answer'),
		rows: [[['🔄 Again', 'speed'], BACK]],
	};
}

function health(f, a, busy) {
	busy('🩺 Looking…');
	let r = require('doorman.doctor').result(), bad = filter(r.checks, (c) => c.level in ['fail', 'warn']);
	return {
		text: sprintf('🩺 %s\n%d of %d checks are fine\n\n%s', length(bad) ? length(bad) + ' to look at' : 'All good', r.counts.ok + r.counts.info, length(r.checks),
			join('\n', map(slice(bad, 0, 12), (c) => (c.level == 'fail' ? '🔴 ' : '🟡 ') + clean(c.title, 80) + (c.detail ? ': ' + clean(c.detail, 120) : '')))),
		rows: [[['🔄 Again', 'health'], BACK]],
	};
}

function ports_text(r) {
	if (!r.time) return '🔓 Not checked since the router started.';
	let lines = [sprintf('🔓 Checked %d devices at %s', r.checked ?? 0, clock(r.time)), ''], fw = r.forwards ?? [];
	for (let d in slice(r.devices ?? [], 0, 15)) push(lines, sprintf('🟡 %s: %s', clean(d.name, 30), join(', ', map(d.ports, (p) => sprintf('%d%s', p.port, p.name ? ' (' + clean(p.name, 30) + ')' : '')))));
	if (!length(r.devices ?? [])) push(lines, '✅ No risky port open at home');
	push(lines, '', length(fw) ? sprintf('%d ports are forwarded from the internet. Details are in the app.', length(fw)) : 'Nothing is forwarded from the internet.');
	return join('\n', lines);
}
function ports() { return { text: ports_text(require('doorman.ports').last()), rows: [[['Check now', 'ports_go'], BACK]] }; }
function ports_go(f, a, busy) {
	busy('🔓 Checking. This takes up to half a minute.');
	return { text: ports_text(bot().act('ports_scan', {}, () => require('doorman.ports').scan())), rows: [[['Check again', 'ports_go'], BACK]] };
}

// --- Small actions ---

let failed = (r) => r?.error ? '❌ ' + clean(r.error, 200) : null;

function approve(f, a) {
	let r = bot().change(a.mac, 'approved', a.hours);
	return device(f, a, failed(r) ?? (a.hours ? '✅ Allowed for 24 hours' : '✅ Approved'));
}
function block(f, a) { return device(f, a, failed(bot().change(a.mac, 'blocked')) ?? 'Blocked now'); }
function set_pause(f, a, on) {
	let b = { mac: a.mac, paused: on, ...(a.minutes ? { minutes: a.minutes } : {}) };
	return device(f, { mac: a.mac }, failed(bot().act('device_set', b, () => dev().set_fields(a.mac, b))));
}

function wake_list(f, a) {
	let off = sort(filter(dev().list(), (d) => !d.online && d.state == 'approved'), (a, b) => b.last_seen - a.last_seen);
	return { text: '💻 Which one should start?\n\nIt has to be set up for Wake-on-LAN, and is usually on a cable.', rows: pages(off, a.page ?? 0, 'wake', 'wake_list').rows };
}
function wake(f, a) {
	return device(f, a, failed(bot().act('wake', { mac: a.mac }, () => dev().wake(a.mac))) ?? '💻 Told it to start. Look again in a minute.');
}

function guest(f, a, busy, said) {
	let g = require('doorman.wifi').guest_status(false), n = filter(g.networks ?? [], (x) => x.guest)[0] ?? g.networks?.[0];
	if (!g.exists) return { text: 'There is no guest WiFi yet. Set it up once in the Doorman app.', rows: [[BACK]] };
	return {
		text: sprintf('🛜 Guest WiFi%s is %s%s%s', n?.ssid ? ' "' + clean(n.ssid, 32) + '"' : '', g.enabled ? 'on' : 'off', g.enabled && g.off_at > core.now() ? ' until ' + clock(g.off_at) : '', said ? '\n\n' + said : ''),
		rows: [[['1 hour', 'guest_set', { hours: 1 }], ['3 hours', 'guest_set', { hours: 3 }], ...(g.enabled ? [['Turn off', 'guest_set', { hours: 0 }]] : [])], [BACK]],
	};
}

// WiFi settings go back by themselves unless somebody says it still works
// (core.apply). Here that is Telegram answering after the change.
function guest_set(f, a, busy) {
	busy('🛜 Changing the guest WiFi. The WiFi may be gone for a few seconds.');
	let r = bot().act('guest_enable', { on: a.hours > 0 }, () => require('doorman.wifi').guest_enable(a.hours > 0, a.hours));
	if (r?.error) return guest(f, a, busy, failed(r));
	let mine = core.pending_id(), ok = false;
	for (let i = 0; i < 5 && !ok; i++) { ok = !bot().call(f, 'getMe', {}, 10).error; if (!ok) sleep(3000); }
	if (ok && core.pending_id() == mine) core.confirm();
	return guest(f, a, busy, ok ? null : '❌ The internet did not come back: the router undoes this in a minute.');
}

function game(f, a, busy, said) {
	let g = require('doorman.game').status();
	if (g.needs_sqm) return { text: '🎮 Game mode needs SQM. Set it up once in the Doorman app: Router, Game mode.', rows: [[BACK]] };
	return {
		text: sprintf('🎮 Game mode is %s%s\n%s%s', g.on ? 'on' : 'off', g.on && g.off_at > core.now() ? ' until ' + clock(g.off_at) : '',
			length(g.gamers) ? sprintf('%d picked devices go first', length(g.gamers)) : 'No device is picked yet: do that in the app', said ? '\n\n' + said : ''),
		rows: [[['2 hours', 'game_set', { hours: 2 }], ...(g.on ? [['Turn off', 'game_set', { hours: 0 }]] : [['Turn on', 'game_set', { hours: -1 }]])], [BACK]],
	};
}
function game_set(f, a, busy) {
	let r = bot().act('game_set', { on: a.hours != 0 }, () => require('doorman.game').set(a.hours != 0, a.hours > 0 ? a.hours : 0));
	return game(f, a, busy, failed(r));
}

function extra(f, a, busy, said) {
	let l = require('doorman.family').list(), rows = [], names = {}, lines = [];
	for (let d in dev().all()) names[d.mac] = name(d);
	for (let q in slice(l.requests, 0, 5)) {
		push(lines, sprintf('🙋 %s asks for %d minutes', names[q.mac] ?? q.mac, q.minutes));
		push(rows, [[sprintf('✅ %s: %d min', names[q.mac] ?? q.mac, q.minutes), 'answer', { mac: q.mac, ok: true }], ['❌ No', 'answer', { mac: q.mac, ok: false }]]);
	}
	for (let p in slice(l.profiles, 0, 12)) {
		let n = clean(p.name, 30);
		push(lines, sprintf('%s: %s', n, p.bonus_until > core.now() ? 'extra time until ' + clock(p.bonus_until) : p.paused_now ? 'paused now' : 'internet on'));
		push(rows, [[n + ' +30 min', 'bonus', { id: p.id, minutes: 30 }], ['+1 hour', 'bonus', { id: p.id, minutes: 60 }]]);
	}
	if (!length(rows)) return { text: 'There are no family profiles yet. Make one in the Doorman app: Family.', rows: [[BACK]] };
	return { text: '⏱ Extra time\n\n' + join('\n', lines) + (said ? '\n\n' + said : ''), rows: [...rows, [BACK]] };
}
function bonus(f, a, busy) { return extra(f, a, busy, failed(bot().act('bonus', { id: a.id, minutes: a.minutes }, () => require('doorman.family').bonus({ id: a.id }, a.minutes)))); }
function answer(f, a, busy) { return extra(f, a, busy, failed(bot().act('ask_answer', { mac: a.mac, ok: a.ok }, () => require('doorman.family').answer(a.mac, a.ok)))); }

function quiet(f) {
	let on = f.quiet > core.now();
	return {
		text: '🔕 ' + (on ? 'Alerts come without sound until ' + clock(f.quiet) + '.' : 'Alerts come with sound.') + '\n\nQuiet alerts still arrive in this chat, only without a sound.',
		rows: [[['1 hour', 'quiet_set', { hours: 1 }], ['Until 7:00', 'quiet_set', { hours: 7 }], ...(on ? [['Sound on', 'quiet_set', { hours: 0 }]] : [])], [BACK]],
	};
}
function quiet_set(f, a) {
	let until = 0, now = core.now();
	if (a.hours == 1) until = now + 3600;
	else if (a.hours) { let t = localtime(now); until = timelocal({ ...t, hour: 7, min: 0, sec: 0, mday: t.mday + (t.hour >= 7 ? 1 : 0), isdst: -1 }); }
	let r = require('doorman.push').quiet(until);
	return quiet({ ...f, quiet: r.error ? f.quiet : until });
}

// --- What cuts people off: only with the second switch ---

const BIG = {
	reconnect: { button: '🌐 Reconnect internet', ask: 'Everyone is without internet for about half a minute. Your internet address may change.', yes: 'Yes, reconnect',
		run: () => bot().act('wan_reconnect', {}, () => require('doorman.internet').reconnect()), done: '🌐 Reconnecting. Send /menu in a minute.' },
	wifi: { button: '🛜 Restart WiFi', ask: 'Every device loses the WiFi for up to half a minute.', yes: 'Yes, restart the WiFi',
		run: () => bot().act('wifi_restart', {}, () => require('doorman.wifi').restart()), done: '🛜 The WiFi restarts. Send /menu in a minute.' },
	router: { button: '🔁 Restart router', ask: 'Internet and WiFi are gone for about 2 minutes.', yes: 'Yes, restart the router',
		run: () => bot().act('reboot', {}, () => require('doorman.system').reboot()), done: '🔁 The router restarts. Send /menu in about 2 minutes.' },
};

function restart(f) {
	if (!f.big) return home(f);
	return { text: '🔁 Restart what? You are asked once more.', rows: [...map(keys(BIG), (k) => [[BIG[k].button, 'sure', { what: k }]]), [BACK]] };
}
function sure(f, a) {
	let b = BIG[a.what];
	if (!f.big || !b) return home(f);
	return { text: sprintf('⚠️ %s?\n\n%s\n\nThis button works for one minute.', substr(b.button, index(b.button, ' ') + 1), b.ask), rows: [[[b.yes, 'big_go', a], ['Cancel', 'home']]], sure: true };
}
function big_go(f, a) {
	let b = BIG[a.what];
	if (!f.big || !b) return home(f);
	let r = b.run();
	return { text: failed(r) ?? b.done, rows: r?.error ? [[BACK]] : [] };
}

const ACTIONS = {
	home, status, devices, device: (f, a) => device(f, a), find, waiting: waiting_list, data, outages, ping, speed, speed_go, health, ports, ports_go, approve, block,
	pause: (f, a) => set_pause(f, a, true), resume: (f, a) => set_pause(f, a, false), wake_list, wake, guest, guest_set, game, game_set,
	extra, bonus, answer, quiet, quiet_set, restart, sure, big_go,
};

// One screen, whatever happens: a mistake in it must not end the process.
function run(f, what, arg, busy) {
	try { return ACTIONS[what](f, arg ?? {}, busy); }
	catch (e) { warn(sprintf('menu %s: %s\n', what, e.message)); return { text: 'Doorman hit a problem with this. The app may know more.', rows: [[BACK]] }; }
}

// A tap: data is "m:<screen>:<place>". Returns what to say when nothing was
// done, or null when Telegram was answered already.
function tap(f, q, n, i) {
	let s = core.read_json(path(n), null), message = q.message?.message_id;
	let item = type(s) == 'object' && s.chat == f.chat && s.until > core.mono() ? s.items?.[i] : null;
	if (!item || !ACTIONS[item.do]) return s && s.until <= core.mono() ? 'Too late: this button is over. Send /menu' : 'This button was used already. Send /menu';
	// First gone, then done: a double tap does nothing twice.
	if (!fs.unlink(path(n))) return 'This button was used already. Send /menu';
	bot().call(f, 'answerCallbackQuery', { callback_query_id: '' + q.id });
	if (type(message) != 'int') message = null;
	let busy = (text) => { if (message) bot().call(f, 'editMessageText', { chat_id: f.chat, message_id: message, text }); };
	show(f, message, run(f, item.do, item.arg, busy));
	return null;
}

// What can be typed. None of them changes anything.
const COMMANDS = [
	{ command: 'menu', description: 'All buttons', do: 'home' },
	{ command: 'status', description: 'How the router is doing', do: 'status' },
	{ command: 'devices', description: 'Who is online', do: 'devices' },
	{ command: 'ping', description: 'Test the connection', do: 'ping' },
	{ command: 'speed', description: 'Speed test (asks first)', do: 'speed' },
	{ command: 'data', description: 'Data used', do: 'data' },
	{ command: 'guest', description: 'Guest WiFi', do: 'guest' },
	{ command: 'outages', description: 'When the internet was down', do: 'outages' },
];

function text(f, t) {
	let m = match(type(t) == 'string' ? t : '', /^\/([a-z]{1,20})(@[A-Za-z0-9_]{1,40})?( |$)/s);
	let c = m ? filter(COMMANDS, (x) => x.command == m[1])[0]?.do ?? (m[1] in ['start', 'help'] ? 'home' : null) : null;
	if (!c) { bot().call(f, 'sendMessage', { chat_id: f.chat, text: 'Send /menu to see the buttons.' }); return; }
	let message = null;
	let busy = (words) => { let r = bot().call(f, 'sendMessage', { chat_id: f.chat, text: words }); if (type(r.result?.message_id) == 'int') message = r.result.message_id; };
	let s = run(f, c, {}, busy);
	show(f, message, s);
}

function forget() { for (let n in screens()) fs.unlink(path(n)); }

return { tap, text, show, home, forget, clean, commands: () => map(COMMANDS, (c) => ({ command: c.command, description: c.description })) };
