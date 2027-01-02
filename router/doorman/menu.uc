// Doorman menu in Telegram and Discord: /menu shows buttons to look at the router and to
// do the small things of the app. buttons.uc talks to them (for Discord through
// discord.uc, in the same words) and has checked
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

// 7 in the morning, today or tomorrow.
function seven() { let t = localtime(core.now()); return timelocal({ ...t, hour: 7, min: 0, sec: 0, mday: t.mday + (t.hour >= 7 ? 1 : 0), isdst: -1 }); }

// Writes a screen down. s: { text, rows: [ [ [label, action, argument], … ], … ], sure,
// keep: seconds, alert: these buttons are under an alert (push.uc) }.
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
		core.write_json(path(n), { chat: f.chat, made: core.mono(), until: core.mono() + (s.sure ? SURE : s.keep ?? KEEP), items, ...(s.alert ? { alert: true } : {}) });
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

let failed = (r) => r?.error ? '❌ ' + clean(r.error, 200) : null;

// --- Looking ---

function waiting() { return filter(dev().all(), (d) => d.state == 'pending'); }

function home(f) {
	let wan = require('doorman.system').wan_status(), list = dev().list(), wait = length(filter(list, (d) => d.state == 'pending'));
	let quiet = f.quiet > core.now(), asks = length(require('doorman.family').list().requests);
	return {
		text: sprintf('🏠 %s\n%s · %d online%s%s', clean(require('doorman.users').router_name(), 40), wan.up ? 'Internet works' : 'No internet',
			length(filter(list, (d) => d.online)), wait ? sprintf(' · %d waiting', wait) : '', quiet ? '\n🔕 Alerts without sound until ' + clock(f.quiet) : ''),
		rows: [
			wait ? [[sprintf('🆕 Waiting devices (%d)', wait), 'waiting']] : [],
			asks ? [[sprintf('🙋 More time (%d)', asks), 'family']] : [],
			[['📊 Status', 'status'], ['📱 Devices', 'devices', { page: 0 }]],
			[['📶 Ping', 'ping'], ['🚀 Speed test', 'speed']],
			[['👥 Who is home', 'people'], ['👪 Family', 'family']],
			[['🛜 Guest WiFi', 'guest'], ['🎮 Game mode', 'game']],
			[...(require('doorman.adguard').installed() ? [['🛡 Ad blocking', 'adblock']] : []), ['🚫 Block a website', 'sites']],
			[['🔕 Quiet alerts', 'quiet'], ['More ›', 'more']],
		],
	};
}

function more(f) {
	return {
		text: '🧰 More',
		rows: [
			[['📈 Data used', 'data'], ['⚡ Outages', 'outages']],
			[['📰 This week', 'report'], ['🩺 Health check', 'health']],
			[['🔓 Open ports', 'ports'], ['🔎 Find a device', 'find', { page: 0 }]],
			[['💻 Wake a PC', 'wake_list', { page: 0 }], ['💡 Lights', 'lights']],
			[['🏝 Holiday mode', 'holiday']],
			[['⬆️ Firmware', 'firmware'], ...(f.big ? [['🔁 Restart…', 'restart']] : [])],
			[BACK],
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
	if (d.state == 'approved' && d.only) push(lines, '', '🌐 Internet only: kept away from the other devices');
	if (d.state == 'approved' && d.paused_now) push(lines, '', '⏸ ' + (d.paused ? d.pause_until > core.now() ? 'Paused until ' + clock(d.pause_until) : 'Paused' : 'Paused by a schedule or its family profile'));
	if (said) push(lines, '', said);
	let rows = [];
	if (d.state != 'approved') push(rows, [['✅ Approve', 'approve', m], ['⏳ 24 hours', 'approve', { ...m, hours: 24 }], ...(d.state == 'pending' ? [['🚫 Block', 'block', m]] : [])]);
	else if (d.paused) push(rows, [['▶️ Resume', 'resume', m]]);
	else push(rows, [['⏸ 30 min', 'pause', { ...m, minutes: 30 }], ['⏸ 1 hour', 'pause', { ...m, minutes: 60 }], ['⏸ Until I resume', 'pause', m]]);
	if (!require('doorman.only').why()) push(rows, [d.state == 'approved' && d.only ? ['🏠 Allow everything', 'only', { ...m, on: false }] : ['🌐 Internet only', d.state == 'approved' ? 'only' : 'approve', d.state == 'approved' ? { ...m, on: true } : { ...m, only: true }]]);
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
	let H = require('doorman.history'), h = H.get(null, 30);
	if (!h.available) return { text: h.small ? 'Not counted: this router is in small-router mode.' : 'Not counted: nlbwmon is missing. The Doorman app can install it.', rows: [[BACK]] };
	let names = {}; for (let d in dev().all()) names[d.mac] = name(d);
	let top = (l) => join('\n', map(slice(l ?? [], 0, 5), (x) => sprintf('  %s: %s', names[x.mac] ?? x.mac, bytes(x.down + x.up))));
	let sum = (l) => { let n = 0; for (let x in l) n += x.down + x.up; return bytes(n); };
	// The app's graph shows the last 24 hours, so both are here, with their names.
	// Counted for less than 30 days: say since when.
	let s = match(h.since ?? '', /^[0-9]+-([0-9]+)-([0-9]+)$/s), short = s && h.since > H.day_key(h.days[0].t);
	return { text: sprintf('📈 Today since midnight: %s\n%s\n\nLast 24 hours: %s\n\n%s: %s\n%s', sum([h.days[length(h.days) - 1]]), top(h.top_today), sum(h.hours),
		short ? sprintf('Since %d/%d', +s[2], +s[1]) : 'Last 30 days', sum(h.days), top(h.top_month)), rows: [[['🔄 Again', 'data'], BACK]] };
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

// Who came home and who left, for the devices this was turned on for.
function people() {
	let st = require('doorman.presence').state(), l = filter(dev().list(), (d) => d.presence);
	if (!length(l)) return { text: '👥 Nobody is watched yet.\n\nIn the Doorman app: Devices, tap somebody\'s phone, Home or away alerts.', rows: [[BACK]] };
	let line = (d) => {
		let s = st[d.mac], at = s?.at > 0 ? ' since ' + clock(s.at) : '';
		return s?.home === true ? '🏠 ' + name(d) + ': home' + at : s?.home === false ? '🚶 ' + name(d) + ': away' + at : '❔ ' + name(d) + ': not known yet';
	};
	return { text: '👥 Who is home\n\n' + join('\n', map(slice(sort(l, (a, b) => (st[b.mac]?.home ? 1 : 0) - (st[a.mac]?.home ? 1 : 0)), 0, 40), line)), rows: [[['🔄 Again', 'people'], BACK]] };
}

function report() {
	let w = require('doorman.weekly'), on = 'daily' in require('doorman.push').conf(core.cursor()).events;
	return { text: '📰 Last 7 days\n\n' + w.text(w.report()), rows: [[[on ? '☀️ No morning summary' : '☀️ Summary every morning', 'daily_set', { on: !on }]], [['🔄 Again', 'report'], BACK]] };
}
function daily_set(f, a) {
	let p = require('doorman.push'), have = filter(p.conf(core.cursor()).events, (e) => e != 'daily'), b = { events: a.on ? [...have, 'daily'] : have };
	let r = bot().act('push_set', { set: b }, () => p.set(b));
	return { text: failed(r) ?? (!a.on ? '☀️ No more morning summary.' : '☀️ You get a short summary every morning at 7.' + (f.on ? '' : '\n\nAlerts are turned off in the Doorman app: turn them on, or it can\'t come.')), rows: [[['‹ This week', 'report'], BACK]] };
}

// Only looks: the upgrade itself needs somebody who sees whether it comes back.
function firmware(f, a, busy) {
	busy('⬆️ Looking for new firmware. This can take a minute.');
	let r = require('doorman.system').firmware_check(), t;
	if (!r.available) t = 'This needs the package owut. The Doorman app can install it: Router, Firmware.';
	else if (r.up_to_date) t = sprintf('✅ OpenWrt %s is the newest for this router.', r.current);
	else if (!length(r.latest)) t = '❌ The update server did not answer. Try again later.';
	else {
		t = sprintf('OpenWrt %s is out. This router has %s.', r.latest, r.current);
		if (r.blocked) t += '\n\n🟡 It can\'t be installed yet: ' + r.blocked;
		let gone = filter(r.outside, (x) => !x.reinstall);
		if (length(gone)) t += '\n\nNot in the new firmware, install again yourself: ' + join(', ', map(gone, (x) => x.name));
		t += '\n\nThe upgrade is only in the Doorman app: Router, Firmware.';
	}
	return { text: '⬆️ ' + clean(t, 1500), rows: [[['🔄 Again', 'firmware'], BACK]] };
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
// The forwards that were set up in the app, to close or to open for an hour. New ones
// are only made in the app.
function forwards(r) {
	let l = slice(require('doorman.lan').get().forwards, 0, 8);
	return {
		text: ports_text(r) + (length(l) ? '\n\n' + join('\n', map(l, (x) => sprintf('%s %s (port %s)%s', x.enabled ? '🟢' : '⚪️', clean(x.name || 'Port forward', 30), clean(x.ext_port, 11), !x.enabled ? ': closed' : x.until ? ': open until ' + clock(x.until) : ': open'))) : ''),
		rows: [...map(l, (x) => [x.enabled ? ['Close ' + clean(x.name || x.ext_port, 24), 'port_set', { id: x.id, on: false }] : ['Open ' + clean(x.name || x.ext_port, 20) + ' for 1 h', 'port_set', { id: x.id, on: true }]]), [['Check now', 'ports_go'], BACK]],
	};
}
function ports() { return forwards(require('doorman.ports').last()); }
function port_set(f, a) {
	let b = { id: a.id, ...(a.on ? { hours: 1 } : { enabled: false }) }, r = bot().act('forward_set', b, () => require('doorman.lan').forward_set(a.id, b)), s = ports();
	return r?.error ? { ...s, text: failed(r) + '\n\n' + s.text } : s;
}
function ports_go(f, a, busy) {
	busy('🔓 Checking. This takes up to half a minute.');
	return forwards(bot().act('ports_scan', {}, () => require('doorman.ports').scan()));
}

// --- Small actions ---

// The WiFi has to help with it, and may not be set up for that yet.
function only_text(r) { return '✅ Internet only now' + (r?.wifi === false ? '. Devices on the same WiFi can still reach it: open it once in the Doorman app to change that' : ''); }
function approve(f, a) {
	let r = bot().change(a.mac, 'approved', a.hours, a.only);
	return device(f, { mac: a.mac }, failed(r) ?? (a.only ? only_text(r) : a.hours ? '✅ Allowed for 24 hours' : '✅ Approved'));
}
function only(f, a) {
	let b = { mac: a.mac, only: !!a.on }, r = bot().act('device_set', b, () => dev().set_fields(a.mac, b));
	return device(f, { mac: a.mac }, failed(r) ?? (a.on ? only_text(r) : '✅ It may reach the other devices'));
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

// The day it ends is picked in the app: here it is on or off, or for some days.
function holiday(f, a, busy, said) {
	let h = require('doorman.holiday').status(), n = length(h.stopped);
	return {
		text: sprintf('🏝 Holiday mode is %s%s\n\n%s%s%s', h.on ? 'on' : 'off', h.on && h.until ? ' until ' + clock(h.until) : '',
			h.on ? (n ? sprintf('Blocked since then: %s', join(', ', map(slice(h.stopped, 0, 10), (d) => clean(d.name || d.mac, 30)))) : 'No new device came near.')
				: 'Guest WiFi off, new devices blocked without asking, and a short report every morning.',
			h.report ? '' : '\n\nAlerts are turned off in the Doorman app: turn them on, or the report can\'t come.', said ? '\n\n' + said : ''),
		rows: [h.on ? [['Turn off', 'holiday_set', { on: false }]] : [['1 week', 'holiday_set', { on: true, days: 7 }], ['2 weeks', 'holiday_set', { on: true, days: 14 }], ['Until I turn it off', 'holiday_set', { on: true }]], [BACK]],
	};
}
function holiday_set(f, a, busy) {
	busy('🏝 One moment.');
	let b = { on: a.on, until: a.days ? core.now() + a.days * 86400 : 0 };
	let r = bot().act('holiday_set', b, () => require('doorman.holiday').set(b));
	if (r?.error) return holiday(f, a, busy, failed(r));
	// The guest WiFi changed with it: say that it still works (as in guest_set).
	if (r?.confirm_within) {
		let mine = core.pending_id(), ok = false;
		for (let i = 0; i < 5 && !ok; i++) { ok = !bot().call(f, 'getMe', {}, 10).error; if (!ok) sleep(3000); }
		if (ok && core.pending_id() == mine) core.confirm();
	}
	return holiday(f, a, busy);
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

function child_state(p) {
	let now = core.now();
	return p.bonus_until > now ? 'extra time until ' + clock(p.bonus_until) : p.paused ? p.pause_until > now ? 'paused until ' + clock(p.pause_until) : 'paused' : p.paused_now ? 'paused by its schedule or daily limit'
		: p.homework_until > now ? 'homework until ' + clock(p.homework_until) : 'internet on';
}
function family(f, a, busy, said) {
	let l = require('doorman.family').list(), rows = [], names = {}, lines = [];
	for (let d in dev().all()) names[d.mac] = name(d);
	for (let q in slice(l.requests, 0, 5)) {
		push(lines, sprintf('🙋 %s asks for %d minutes', names[q.mac] ?? q.mac, q.minutes));
		push(rows, [[sprintf('✅ %s: %d min', names[q.mac] ?? q.mac, q.minutes), 'answer', { mac: q.mac, ok: true }], ['❌ No', 'answer', { mac: q.mac, ok: false }]]);
	}
	let kids = slice(l.profiles, 0, 20);
	for (let p in kids) push(lines, sprintf('%s: %s', clean(p.name, 30), child_state(p)));
	for (let i = 0; i < length(kids); i += 2) push(rows, map(slice(kids, i, i + 2), (p) => ['👤 ' + clean(p.name, 30), 'child', { id: p.id }]));
	if (!length(rows)) return { text: (said ? said + '\n\n' : '') + 'There are no family profiles yet. Make one in the Doorman app: Family.', rows: [[BACK]] };
	return { text: '👪 Family\n\n' + join('\n', lines) + (said ? '\n\n' + said : ''), rows: [...rows, [BACK]] };
}

function child(f, a, busy, said) {
	let p = filter(require('doorman.family').list().profiles, (x) => x.id == a.id)[0], m = { id: a.id };
	if (!p) return family(f, a, busy, 'This profile is gone.');
	let n = length(p.macs);
	return {
		text: sprintf('👤 %s\n%s\n%s%s', clean(p.name, 30), child_state(p), n == 1 ? '1 device' : n + ' devices', said ? '\n\n' + said : ''),
		rows: [
			p.paused ? [['▶️ Resume', 'child_pause', { ...m, on: false }]]
				: [['⏸ 30 min', 'child_pause', { ...m, on: true, minutes: 30 }], ['⏸ 1 hour', 'child_pause', { ...m, on: true, minutes: 60 }], ['⏸ Until 7:00', 'child_pause', { ...m, on: true, seven: true }]],
			[['⏱ +30 min', 'bonus', { ...m, minutes: 30 }], ['⏱ +1 hour', 'bonus', { ...m, minutes: 60 }], ...(p.bonus_until ? [['End extra time', 'bonus', { ...m, minutes: 0 }]] : [])],
			[['🔄 Again', 'child', m], ['‹ Family', 'family'], BACK],
		],
	};
}
function child_pause(f, a, busy) {
	let b = { paused: !!a.on, ...(a.seven ? { minutes: int((seven() - core.now() + 59) / 60) } : a.minutes ? { minutes: a.minutes } : {}) };
	return child(f, a, busy, failed(bot().act('family_set', { id: a.id, set: b }, () => require('doorman.family').set(a.id, b))));
}
function bonus(f, a, busy) { return child(f, a, busy, failed(bot().act('bonus', { id: a.id, minutes: a.minutes }, () => require('doorman.family').bonus({ id: a.id }, a.minutes)))); }
function answer(f, a, busy) {
	let fam = require('doorman.family'), d = get(a.mac), n = fam.asks()[a.mac]?.minutes, r = bot().act('ask_answer', { mac: a.mac, ok: a.ok }, () => fam.answer(a.mac, a.ok));
	return family(f, a, busy, failed(r) ?? sprintf(a.ok ? '✅ %s has %d more minutes' : '❌ %s gets no more time', d ? name(d) : a.mac, n));
}

// Ad blocking (AdGuard Home). Only numbers: which sites were asked for stays
// between the router and the app.
function adblock(f, a, busy, said) {
	let g = require('doorman.adguard').day(), why = !g.installed ? 'AdGuard Home is not installed. The Doorman app can do that.' : !g.running ? 'AdGuard Home is not running.'
		: !g.connected ? 'Connect AdGuard Home once in the Doorman app: Ad blocking.' : g.error ? '❌ ' + clean(g.error, 200) : null;
	if (why) return { text: '🛡 ' + why, rows: [[['🔄 Again', 'adblock'], BACK]] };
	return {
		text: sprintf('🛡 Ad blocking is %s\n\n%s%s', g.protection ? 'on' : g.paused_ms > 0 ? 'paused until ' + clock(core.now() + int(g.paused_ms / 1000)) : 'off',
			g.counted ? sprintf('%s: %d blocked of %d (%d%%)', g.today ? 'Today' : 'Last 24 hours', g.blocked, g.queries, g.queries ? int(g.blocked * 100 / g.queries) : 0) : 'No numbers yet', said ? '\n\n' + said : ''),
		rows: [g.protection ? [['⏸ 10 min', 'adblock_set', { minutes: 10 }], ['⏸ 1 hour', 'adblock_set', { minutes: 60 }]] : [['▶️ Turn on now', 'adblock_set', { minutes: 0 }]], [['🔄 Again', 'adblock'], BACK]],
	};
}
function adblock_set(f, a, busy) {
	let b = { enabled: !a.minutes, minutes: a.minutes };
	return adblock(f, a, busy, failed(bot().act('adguard_set', b, () => require('doorman.adguard').set_protection(b.enabled, b.minutes))) ?? (a.minutes ? 'Load the page again that did not work.' : null));
}

// --- Blocked websites: for everyone (AdGuard Home) or for a family profile ---

// Without these the bot or the app's way home from outside would stop working.
const NEEDED = ['api.telegram.org', 'controlplane.tailscale.com', 'login.tailscale.com'];

function sites(f, a, busy, said) {
	let lines = [], rows = [], g = require('doorman.adguard'), add = (site, who, arg) => {
		push(lines, sprintf('%s: %s', who, clean(site, 60)));
		if (length(rows) < 12) push(rows, [[sprintf('Allow %s (%s)', clean(site, 40), who), 'site_set', { site, on: false, ...arg }]]);
	};
	if (g.ready()) for (let s in g.rules_of().blocked ?? []) add(s, 'Everyone', {});
	for (let id, p in require('doorman.family').profiles(core.cursor())) for (let s in p.blocks.sites) add(s, clean(p.name, 30), { id });
	return {
		text: '🚫 Blocked websites\n\n' + (length(lines) ? join('\n', slice(lines, 0, 40)) : 'None yet.') + '\n\nTo block one, send for example:\n/block example.com' + (said ? '\n\n' + said : ''),
		rows: [...rows, [BACK]],
	};
}

// "/block example.com" only asks for whom. The button does it.
function block_ask(f, a) {
	let s = require('doorman.block').site(substr(a.site ?? '', 0, 300)), rows = [];
	if (!s) return { text: 'That is not a website. Send it like this:\n/block example.com', rows: [[['🚫 Blocked websites', 'sites'], BACK]] };
	if (require('doorman.adguard').ready()) push(rows, [['🏠 Everyone', 'site_set', { site: s, on: true }]]);
	let kids = require('doorman.family').profiles(core.cursor());
	for (let id in slice(keys(kids), 0, 20)) push(rows, [['👤 ' + clean(kids[id].name, 30), 'site_set', { site: s, on: true, id }]]);
	if (!length(rows)) return { text: 'Blocking a website needs AdGuard Home (for everyone) or a family profile (for a child). Both are in the Doorman app.', rows: [[BACK]] };
	return { text: sprintf('🚫 Block %s for whom?\n\nEverything that ends in .%s is blocked too.', s, s), rows: [...rows, [['Cancel', 'home']]] };
}

// on: block; otherwise allow again. back: the rule AdGuard Home had before.
function site_set(f, a, busy) {
	let who = 'everyone', r, back = null, s = a.site;
	if (a.id) {
		let fam = require('doorman.family'), p = fam.profiles(core.cursor())[a.id];
		if (!p) return sites(f, a, busy, 'This profile is gone.');
		who = clean(p.name, 30);
		if (a.on && s in p.blocks.sites) return sites(f, a, busy, sprintf('%s is blocked for %s already.', s, who));
		let b = { blocks: { apps: p.blocks.apps, sites: a.on ? [...p.blocks.sites, s] : filter(p.blocks.sites, (x) => x != s) } };
		r = bot().act('family_set', { id: a.id, set: b }, () => fam.set(a.id, b));
	} else {
		if (a.on && length(filter(NEEDED, (n) => n == s || substr(n, -length(s) - 1) == '.' + s)))
			return sites(f, a, busy, sprintf('❌ %s can\'t be blocked for everyone: the router needs it itself.', s));
		let g = require('doorman.adguard'), have = g.rules_of();
		if (have.error) return sites(f, a, busy, failed(have));
		if (a.on && s in have.blocked) return sites(f, a, busy, s + ' is blocked for everyone already.');
		if (s in have.allowed) back = 'allow';
		let b = { domain: s, action: a.on ? 'block' : a.back ?? 'remove' };
		r = bot().act('adguard_rule', b, () => g.rule(b.domain, b.action));
	}
	if (r?.error) return sites(f, a, busy, failed(r));
	if (!a.on) return sites(f, a, busy, sprintf('✅ %s works again for %s. It can take a few minutes.', s, who));
	return {
		text: sprintf('🚫 %s is blocked for %s.\n\nWhat is open already may work for a few more minutes.', s, who),
		rows: [[['↩️ Undo', 'site_set', { site: s, on: false, ...(a.id ? { id: a.id } : {}), ...(back ? { back } : {}) }]], [['🚫 Blocked websites', 'sites'], BACK]],
	};
}

// --- The router's own lights ---

const NIGHT = { lights_off: '23:00', lights_on: '07:00' };

function lights(f, a, busy, said) {
	if (!length(require('doorman.system').leds().leds)) return { text: '💡 This router has no lights that can be switched.', rows: [[BACK]] };
	let off = core.cursor().get('doorman', 'main', 'lights_off') == '1', l = filter(require('doorman.sched').list().schedules, (s) => NIGHT[s.action] && s.enabled && !s.date);
	let ours = filter(l, (s) => s.time == NIGHT[s.action] && s.days == '1234567');
	return {
		text: sprintf('💡 The lights are %s%s%s', off ? 'off' : 'on', length(l) ? '\n\n' + join('\n', map(l, (s) => sprintf('%s: %s', s.time, s.action == 'lights_off' ? 'off' : 'on'))) : '', said ? '\n\n' + said : ''),
		rows: [
			[off ? ['Turn on', 'lights_set', { on: true }] : ['Turn off', 'lights_set', { on: false }]],
			length(ours) ? [['No longer off at night', 'lights_night', { on: false }]] : length(l) ? [] : [['🌙 Off from 23:00 to 7:00', 'lights_night', { on: true }]],
			[BACK],
		],
	};
}
function lights_set(f, a, busy) { return lights(f, a, busy, failed(bot().act('lights', { on: a.on }, () => require('doorman.system').lights(a.on)))); }
function lights_night(f, a, busy) {
	let s = require('doorman.sched'), bad = null, have = filter(s.list().schedules, (x) => NIGHT[x.action] && x.time == NIGHT[x.action] && x.days == '1234567');
	for (let x in have) { let r = bot().act('schedule_del', { id: x.id }, () => s.del(x.id)); bad ??= failed(r); }
	if (a.on) for (let k, t in NIGHT) { let r = bot().act('schedule_add', { action: k, time: t }, () => s.add(k, t)); bad ??= failed(r); }
	return lights(f, a, busy, bad);
}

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
	else if (a.hours) until = seven();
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
	home, more, people, report, daily_set, firmware, family, child, child_pause, adblock, adblock_set, sites, block_ask, site_set, lights, lights_set, lights_night,
	status, devices, device: (f, a) => device(f, a), find, waiting: waiting_list, data, outages, ping, speed, speed_go, health, ports, ports_go, port_set, approve, only, block,
	pause: (f, a) => set_pause(f, a, true), resume: (f, a) => set_pause(f, a, false), wake_list, wake, guest, guest_set, holiday, holiday_set, game, game_set,
	bonus, answer, quiet, quiet_set, restart, sure, big_go,
};

// One screen, whatever happens: a mistake in it must not end the process.
function run(f, what, arg, busy) {
	try { return ACTIONS[what](f, arg ?? {}, busy); }
	catch (e) { warn(sprintf('menu %s: %s\n', what, e.message)); return { text: 'Doorman hit a problem with this. The app may know more.', rows: [[BACK]] }; }
}

// Says that it takes a while: in the message that was tapped (box.message), or
// in a new one, which then becomes the answer.
function busy_in(f, box) {
	return (words) => {
		if (box.message) { bot().call(f, 'editMessageText', { chat_id: f.chat, message_id: box.message, text: words }); return; }
		let r = bot().call(f, 'sendMessage', { chat_id: f.chat, text: words });
		if (type(r.result?.message_id) == 'int') box.message = r.result.message_id;
	};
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
	let box = { message: type(message) == 'int' ? message : null };
	// An alert stays as it is, without its buttons. The answer is a new message.
	if (s.alert) {
		if (box.message) bot().call(f, 'editMessageReplyMarkup', { chat_id: f.chat, message_id: box.message, reply_markup: { inline_keyboard: [] } });
		box.message = null;
	}
	let r = run(f, item.do, item.arg, busy_in(f, box));
	show(f, box.message, r);
	return null;
}

// What can be typed. None of them changes anything.
const COMMANDS = [
	{ command: 'menu', description: 'All buttons', do: 'home' },
	{ command: 'status', description: 'How the router is doing', do: 'status' },
	{ command: 'devices', description: 'Who is online', do: 'devices' },
	{ command: 'home', description: 'Who is home', do: 'people' },
	{ command: 'family', description: 'Pause or extra time for children', do: 'family' },
	{ command: 'block', description: 'Block a website: /block example.com', do: 'sites' },
	{ command: 'ping', description: 'Test the connection', do: 'ping' },
	{ command: 'speed', description: 'Speed test (asks first)', do: 'speed' },
	{ command: 'data', description: 'Data used', do: 'data' },
	{ command: 'guest', description: 'Guest WiFi', do: 'guest' },
	{ command: 'outages', description: 'When the internet was down', do: 'outages' },
];

function text(f, t) {
	let m = match(type(t) == 'string' ? t : '', /^\/([a-z]{1,20})(@[A-Za-z0-9_]{1,40})?( |$)/s);
	let rest = m ? trim(substr(t, length(m[0]))) : '';
	let c = m ? filter(COMMANDS, (x) => x.command == m[1])[0]?.do ?? (m[1] in ['start', 'help'] ? 'home' : null) : null;
	if (!c) { bot().call(f, 'sendMessage', { chat_id: f.chat, text: 'Send /menu to see the buttons.' }); return; }
	let arg = {}, box = {};
	if (c == 'sites' && length(rest)) { c = 'block_ask'; arg = { site: rest }; }
	let s = run(f, c, arg, busy_in(f, box));
	show(f, box.message, s);
}

function forget() { for (let n in screens()) fs.unlink(path(n)); }

return { tap, text, show, home, forget, clean, keys_for, seven, commands: () => map(COMMANDS, (c) => ({ command: c.command, description: c.description })) };
