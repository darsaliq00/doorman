// Doorman router alerts sent by the router itself: to an ntfy topic, a
// Telegram chat, a Discord channel or any other address that takes a web
// request (a webhook). Straight from the router to the service the owner
// picked, with nothing of Doorman in between, so it also works while the
// phone sleeps or the app isn't installed.
//
// The watch loop looks for new events (core.event), and sends in the
// background: a slow service never holds anything up. What can't be sent
// (no internet) waits in RAM and is tried again, so "the internet was down"
// arrives once it is back.
//
// What children do online is never sent: that stays between the router and
// the people who may see it in the app.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const STATE = core.RUN + '/push.json';
const JOB = core.RUN + '/push.job', TEST = core.RUN + '/push.test', DONE = core.RUN + '/push.done';
const COOLDOWN = 300;                      // the same alert at most every 5 minutes
const PER_HOUR = 30;
const QUEUE = 20, KEEP_FOR = 86400;        // waiting alerts, and for how long
const RETRY = [30, 60, 300, 900];

const SERVICES = {
	ntfy:     { title: 'ntfy', needs: ['url'], optional: ['token'] },
	telegram: { title: 'Telegram', needs: ['token', 'chat'], optional: [] },
	discordbot: { title: 'Discord bot', needs: ['token', 'chat'], optional: [] },
	discord:  { title: 'Discord', needs: ['url'], optional: [] },
	webhook:  { title: 'Another service (webhook)', needs: ['url'], optional: ['token'] },
};

// What can be sent, and whether it is at first. The apps show this list as it is.
const EVENTS = [
	{ id: 'internet', title: 'Internet was down', kinds: ['wan_down', 'wan_up'], on: true },
	{ id: 'new_device', title: 'New device', kinds: ['new_device', 'temp_over'], on: true },
	{ id: 'reboot', title: 'Power cuts and unexpected restarts', kinds: ['unexpected_reboot'], on: true },
	{ id: 'temp', title: 'Router running hot', kinds: ['temp_high', 'temp_ok'], on: true },
	{ id: 'login', title: 'SSH or LuCI login', kinds: ['login'], on: true, note: 'At most once an hour for the same address' },
	{ id: 'flash', title: 'Router storage almost full', kinds: ['flash_low'], on: true },
	{ id: 'selfcheck', title: 'Problem after an update', kinds: ['selfcheck', 'reverted'], on: true },
	{ id: 'ports', title: 'Bad cable or port', kinds: ['port_slow', 'port_errors', 'port_drops', 'port_loop'], on: true },
	{ id: 'odd', title: 'A camera or smart device uploads far more than usual', kinds: ['odd_upload'], on: true, note: 'Pick the devices in the app: Router, Network guard' },
	{ id: 'second_dhcp', title: 'A second router hands out addresses', kinds: ['second_dhcp'], on: true },
	{ id: 'port_closed', title: 'A port that was open for a while closed', kinds: ['port_closed'], on: false },
	{ id: 'download', title: 'A download to the USB drive is done or failed', kinds: ['download'], on: false },
	{ id: 'dns', title: 'Encrypted DNS stopped or works again', kinds: ['dns_plain', 'dns_encrypted'], on: false },
	{ id: 'failover', title: 'Switched to backup internet', kinds: ['failover', 'failback'], on: true },
	{ id: 'loss', title: 'ISP dropping packets', kinds: ['isp_loss', 'isp_ok'], on: false },
	{ id: 'wan_ip', title: 'Internet address changed', kinds: ['wan_ip', 'ddns'], on: false },
	{ id: 'firmware', title: 'Firmware update available', kinds: ['firmware_available'], on: false },
	{ id: 'more_time', title: 'A child asks for more time', kinds: ['time_request'], on: false },
	{ id: 'limits', title: 'Device reached its data limit', kinds: ['data_limit', 'data_day_limit'], on: false },
	{ id: 'presence', title: 'A device came home or left', kinds: ['came_home', 'left_home'], on: false,
		note: 'Pick the devices under Devices. "Left" comes a few minutes after a device is gone, because phones also drop off while they sleep. How long is up to you, there' },
	{ id: 'visitor', title: 'A visitor with a card came', kinds: ['visitor'], on: false, note: 'When they join the guest WiFi' },
	{ id: 'channel', title: 'WiFi moved to a quieter channel at night', kinds: ['channel_moved', 'channel_back'], on: false },
	{ id: 'schedule', title: 'Scheduled action ran', kinds: ['schedule'], on: false },
	{ id: 'daily', title: 'Short summary every morning', kinds: ['daily_summary'], on: false, note: 'About yesterday, at 7 o\'clock' },
	{ id: 'weekly', title: 'Weekly report', kinds: ['weekly_report'], on: false, note: 'On Sunday evening' },
];

// Buttons under an alert in Telegram or from a Discord bot, when the menu is on: they open a screen
// of menu.uc. New devices have their own (buttons.uc).
function under(kind, d) {
	switch (kind) {
	case 'wan_up': case 'isp_loss': case 'failover': case 'failback': return [[['📶 Ping', 'ping'], ['⚡ Outages', 'outages']]];
	case 'firmware_available': return [[['⬆️ Show details', 'firmware']]];
	case 'time_request': return d.mac ? [[[sprintf('✅ Yes, %d min', d.minutes ?? 0), 'answer', { mac: d.mac, ok: true }], ['❌ No', 'answer', { mac: d.mac, ok: false }]]] : null;
	case 'odd_upload': return d.mac ? [[['🚫 Block it', 'block', { mac: d.mac }], ['📱 Show the device', 'device', { mac: d.mac }]]] : null;
	case 'came_home': case 'left_home': return [[['👥 Who is home', 'people']]];
	case 'data_limit': case 'data_day_limit': return d.mac ? [[['📱 Show the device', 'device', { mac: d.mac }]]] : null;
	case 'temp_high': case 'flash_low': case 'selfcheck': case 'unexpected_reboot': case 'daily_summary': return [[['📊 Status', 'status'], ['🏠 Menu', 'home']]];
	}
	return null;
}

function conf(c) {
	let g = (o) => c.get('doorman', 'push', o) ?? '';
	let ev = c.get('doorman', 'push', 'event');
	return {
		on: g('on') == '1', service: g('service'), url: g('secret_url'), token: g('token'), chat: g('secret_chat'), dm: g('secret_dm'), buttons: g('buttons') == '1',
		// The menu in Telegram or Discord, with what cuts people off, and no sound until then.
		menu: g('menu') == '1', big: g('big') == '1', quiet: +(g('quiet_until') || 0),
		events: g('chosen') == '1' ? (type(ev) == 'array' ? ev : ev ? [ev] : []) : map(filter(EVENTS, (e) => e.on), (e) => e.id),
	};
}

// --- The words ---

function length_text(s) {
	return s < 60 ? s + ' s' : s < 3600 ? int((s + 30) / 60) + ' min'
		: s < 86400 ? sprintf('%d h %d min', int(s / 3600), int(s % 3600 / 60)) : sprintf('%d d %d h', int(s / 86400), int(s % 86400 / 3600));
}

function size_text(b) {
	return b >= 1073741824 ? sprintf('%.1f GB', b / 1073741824.0) : sprintf('%d MB', int((b ?? 0) / 1048576));
}

function who(d) { return d.name || d.hostname || d.mac || 'A device'; }

// Title, text and whether it is urgent, or null for what isn't sent.
function describe(kind, d) {
	switch (kind) {
	case 'new_device':
		return core.settings().enforce
			? ['New device is waiting', sprintf('%s (%s) has no internet until you approve it in the Doorman app.', who(d), d.mac ?? '')]
			: ['New device', sprintf('%s (%s) joined the network.', who(d), d.mac ?? '')];
	case 'temp_over': return ['24 hours are over', sprintf('%s (%s) has no internet until you approve it again.', who(d), d.mac ?? '')];
	case 'unexpected_reboot':
		return (d.off ?? 0) > 0 ? ['Router was off for about ' + length_text(d.off), 'Probably a power cut, or someone pulled the plug.', true]
			: ['Router restarted unexpectedly', 'It started again without being told to: a short power cut, or it crashed.', true];
	case 'temp_high': return ['Router is running hot', sprintf('%d °C for 5 minutes. Make sure it has air around it.', d.celsius ?? 0), true];
	case 'temp_ok': return ['Router cooled down', sprintf('Its temperature is back to normal (%d °C).', d.celsius ?? 0)];
	case 'login': return [sprintf('New %s login', d.via == 'luci' ? 'LuCI' : 'SSH'),
		sprintf('%s logged in from %s. If that wasn\'t you, change the router password.', d.user ?? '', d.from ?? ''), true];
	case 'flash_low': return ['Router storage almost full', sprintf('Only %d KB free. Remove packages you don\'t use.', d.free_kb ?? 0), true];
	case 'selfcheck': return [length(d.failed ?? []) ? 'Problem after an update' : 'Router fixed a problem after the update',
		join(' ', [...map(d.fixed ?? [], (x) => 'Fixed: ' + x + '.'), ...map(d.failed ?? [], (x) => 'Still wrong: ' + x + '.')])];
	case 'reverted': return ['Settings change undone', 'The router undid a change because the app couldn\'t confirm it.'];
	case 'failover': return ['Using the backup internet', 'The main connection has no internet, so the router switched over.', true];
	case 'failback': return ['Back on the main internet', 'The main connection works again.'];
	case 'port_slow': return [sprintf('%s is only %d Mbps', d.name ?? d.port, d.speed ?? 0), sprintf('It can do %d Mbps. Often a bad cable or a loose plug.', d.could ?? 1000)];
	case 'port_errors': return [sprintf('Cable errors on %s', d.name ?? d.port), sprintf('%d damaged packets in the last hour. Try another cable.', d.errors ?? 0)];
	case 'port_drops': return [sprintf('%s keeps losing its link', d.name ?? d.port), sprintf('%d times in %d min. Often a loose plug or a bad cable.', d.times ?? 0, d.minutes ?? 60)];
	case 'port_loop': return [sprintf('Loop on %s', d.name ?? d.port), 'A cable leads back to the switch. Unplug it, or the whole network gets slow.', true];
	case 'odd_upload': return [who(d) + ' uploads far more than usual', sprintf('%s today. Its biggest day in two weeks was %s. If that isn\'t you, block it and change its password.', size_text(d.used), size_text(d.usual)), true];
	case 'download': return d.ok ? ['Download finished', sprintf('%s is on the USB drive, in Downloads.', d.name), false] : ['Download failed', sprintf('%s: %s.', d.name, d.error ?? 'unknown error'), false];
	case 'port_closed': return ['Port closed again', sprintf('%s (port %s) was open for a while and is closed now.', d.name || 'Port forward', d.port), false];
	case 'second_dhcp': return ['A second router hands out addresses', sprintf('%s (%s)%s answers devices that join. They may get no internet. Unplug it, or put its cable in the LAN port and turn off its DHCP server.',
		d.name || d.ip || 'A device', d.mac ?? '', d.port ? ' on ' + d.port : ''), true];
	case 'channel_moved': return [sprintf('WiFi moved to channel %d', d.to ?? 0), sprintf('%s: channel %d had too many neighbours tonight.', d.band == '5g' ? '5 GHz' : '2.4 GHz', d.from ?? 0)];
	case 'channel_back': return ['WiFi stayed on its channel', sprintf('%s: channel %d looked better, but the WiFi did not come back there, so the router went back to %d.', d.band == '5g' ? '5 GHz' : '2.4 GHz', d.to ?? 0, d.from ?? 0)];
	case 'dns_plain': return ['Encrypted DNS does not answer', sprintf('The router asks %s without encryption until it is back.', d.provider ?? '')];
	case 'dns_encrypted': return ['Encrypted DNS works again', sprintf('Lookups through %s are encrypted again.', d.provider ?? '')];
	case 'isp_loss': return ['Your ISP is dropping packets', sprintf('%d of 60 pings lost in the last minute.', max(d.isp_lost ?? 0, d.net_lost ?? 0))];
	case 'isp_ok': return ['Connection back to normal', 'No more packet loss to your ISP.'];
	case 'wan_ip': return ['Internet address changed', sprintf('%s is now %s.', d.old ?? '', d.new ?? '')];
	case 'ddns': return [sprintf('%s points to the new address', d.host ?? ''), sprintf('The internet address is now %s.', d.ip ?? '')];
	case 'firmware_available': return ['Firmware update available', sprintf('OpenWrt %s is out (this router has %s).', d.latest ?? '', d.current ?? '')];
	case 'data_limit': return [who(d) + ' reached its data limit', sprintf('%s of %s this month.%s', size_text(d.used), size_text(d.cap), d.paused ? ' Its internet is paused.' : '')];
	case 'data_day_limit': return [who(d) + ' reached its daily data limit', sprintf('%s of %s today.%s', size_text(d.used), size_text(d.cap), d.paused ? ' Its internet is paused.' : '')];
	case 'time_request': return [who(d) + ' asks for more time', sprintf('%d minutes more internet. Answer in the Doorman app.', d.minutes ?? 0)];
	case 'visitor': return [(d.name || 'A visitor') + (d.back ? ' is back' : ' is here'), 'They joined the guest WiFi with their visitor card.'];
	case 'came_home': return [who(d) + ' came home', 'It joined the network.'];
	case 'left_home': return [who(d) + ' left', (d.at ?? 0) > 1e9 ? sprintf('Last heard at %02d:%02d.', localtime(d.at).hour, localtime(d.at).min) : 'It is no longer on the network.'];
	case 'daily_summary': return [d.holiday ? 'Holiday mode: all quiet at home?' : 'Good morning', require('doorman.weekly').text(d)];
	case 'weekly_report': return ['Your network this week', require('doorman.weekly').text(d)];
	case 'schedule': return ['Scheduled: ' + (d.title ?? ''), 'Done by the router\'s schedule.'];
	}
	return null;
}

// --- Sending ---

function clip(s, n) { return length(s) > n ? substr(s, 0, n) : s; }

// The address, the JSON it gets and a login (auth: a token, login: the whole header). m: { title, text, urgent, kind, time }.
function request(f, router, m) {
	// Devices choose their own names, and what isn't proper text gets refused.
	let clean = require('doorman.menu').clean, title = clean(sprintf('[%s] %s', router, m.title), 300);
	let text = clean(m.text, 3000);
	// Late, because there was no internet: say when it was.
	if (f.service != 'discord' && core.now() - m.time > 600) { let t = localtime(m.time); text += sprintf(' (at %02d:%02d)', t.hour, t.min); }
	switch (f.service) {
	case 'ntfy': {
		let p = match(f.url, /^(https?:\/\/.+)\/([A-Za-z0-9_-]{1,64})\/?$/s);
		return { url: p[1] + '/', auth: f.token,
			body: { topic: p[2], title, message: text, priority: m.urgent ? 4 : 3, tags: [m.urgent ? 'warning' : 'house'] } };
	}
	case 'telegram': case 'discordbot': {
		let all = title + '\n' + text, keys_ = m.buttons ? require('doorman.buttons').offer(f, m.buttons, m.mac, all)
			: m.rows && require('doorman.buttons').menu_on(f) ? require('doorman.menu').keys_for(f, { rows: m.rows, alert: true, ...(m.kind == 'time_request' ? { keep: 3600 } : {}) }) : null;
		if (f.service == 'discordbot') return require('doorman.discord').alert(f, all, m.urgent, keys_, f.quiet > core.now());
		return { url: 'https://api.telegram.org/bot' + f.token + '/sendMessage', body: { chat_id: f.chat, text: all, disable_web_page_preview: true, ...(f.quiet > core.now() ? { disable_notification: true } : {}), ...(keys_ ? { reply_markup: keys_ } : {}) } };
	}
	case 'discord': {
		// A card for each alert, with its own time: Discord runs plain messages
		// that come close together into one. A device can call itself "@everyone".
		let t = gmtime(m.time);
		return { url: f.url, body: { embeds: [{ title: clip(replace(title, /[*_`~|]/g, ' '), 250), description: clip(text, 1900),
			color: m.urgent ? 0xE5484D : 0x3B82F6, timestamp: sprintf('%04d-%02d-%02dT%02d:%02d:%02dZ', t.year, t.mon, t.mday, t.hour, t.min, t.sec) }],
			allowed_mentions: { parse: [] } } };
	}
	}
	return { url: f.url, auth: f.token, body: { router, event: m.kind, title: m.title, text, urgent: !!m.urgent, time: m.time } };
}

// A shell command that sends it and prints "rc=… http=…". The address and the
// login go in files only root can read, not on a command line; uclient-fetch
// can only take them there. seconds: how long it may take.
function command(r, base, seconds) {
	let q = (s) => replace(replace('' + s, /\\/g, '\\\\'), /"/g, '\\"');
	let body = base + '.body', opts = base + '.curl', out = base + '.out';
	core.ensure_dir(core.RUN);
	for (let x in [body, opts, out]) { fs.writefile(x, ''); fs.chmod(x, 0600); }
	// raw: a file instead of JSON (a bot's picture).
	let kind = r.raw?.type ?? 'application/json';
	fs.writefile(body, r.raw ? r.raw.data : sprintf('%J', r.body));
	let clean = sprintf('rm -f %s %s', body, opts), agent = r.agent ?? 'Doorman-Router/1.0', login = length(r.auth ?? '') ? 'Bearer ' + r.auth : r.login ?? '', plain = r.body == null && !r.raw;
	if (fs.stat('/usr/bin/curl')) {
		fs.writefile(opts, sprintf('url = "%s"\nuser-agent = "%s"\n%s%s%s',
			q(r.url), q(agent), r.verb ? sprintf('request = "%s"\n', r.verb) : '', length(login) ? sprintf('header = "Authorization: %s"\n', q(login)) : '',
			plain ? '' : sprintf('header = "Content-Type: %s"\ndata-binary = "@%s"\n', kind, body)));
		return sprintf('h=$(curl -s --connect-timeout 8 -m %d -K %s -o %s -w "%%{http_code}" 2>/dev/null); echo "rc=$? http=$h"; %s', seconds ?? 15, opts, out, clean);
	}
	return sprintf('uclient-fetch -q -T %d -U %s %s %s -O %s %s 2>/dev/null; echo "rc=$? http=0"; %s', seconds ?? 12, core.shq(agent),
		length(login) ? '--header=' + core.shq('Authorization: ' + login) : '', plain ? '' : sprintf('--header="Content-Type: %s" --post-file=%s', kind, body), out, core.shq(r.url), clean);
}

// What came of it: null when it arrived, or why not. stop: trying again won't help.
function outcome(f, line, base) {
	let m = match(line ?? '', /rc=([0-9]+) http=([0-9]+)/);
	let answer = core.parse_json(fs.readfile(base + '.out', 2000), {});
	fs.unlink(base + '.out');
	let name = f.service == 'webhook' ? 'The address' : f.service == 'discordbot' ? 'Discord' : SERVICES[f.service].title;
	if (!m) return { error: name + ' did not answer' };
	let rc = +m[1], http = +m[2];
	if (rc == 0 && (http == 0 || (http >= 200 && http < 300))) return null;
	let why = type(answer) == 'object' ? (answer.description ?? answer.error ?? answer.message) : null;
	why = type(why) == 'string' ? ': ' + clip(replace(why, /[[:cntrl:]]+/g, ' '), 120) : '';
	if (http == 429 || http >= 500) return { error: sprintf('%s is busy (%d)', name, http) };
	if (http in [401, 403]) return { error: name + ' refused it: check the token or the address' + why, stop: true };
	if (http == 404) return { error: name + ' does not know that address: check it' + why, stop: true };
	if (http >= 300) return { error: sprintf('%s refused it (%d)%s', name, http, why), stop: true, http };
	// uclient-fetch: 8 is an answer that isn't "OK".
	if (http == 0 && rc == 8) return { error: name + ' refused it: check the address and the token', stop: true, http: 0 };
	return { error: name + ' could not be reached' };
}

function router_name() { return clip(require('doorman.users').router_name(), 40); }

// --- Watching ---

function load() {
	let st = core.read_json(STATE, null);
	if (st) return st;
	// After a start everything since then counts, otherwise only what's new.
	let up = +(split(fs.readfile('/proc/uptime') ?? '0', ' ')[0]);
	return { seq: up < 900 ? 0 : core.seq(), queue: [], last: {}, sent: [] };
}

// When the outage began that ends with event e, if it is still in the list:
// alerts may have been turned on in the middle of it.
function down_before(e) {
	let last = null;
	for (let x in core.events(0)) if (x.seq < e.seq && x.kind in ['wan_down', 'wan_up']) last = x;
	return last?.kind == 'wan_down' ? last.data?.since ?? last.time : null;
}

function save(st) { core.ensure_dir(core.RUN); core.write_json(STATE, st); }

function enqueue(st, e, d, now, f) {
	// Down, then back: one message at the end, as nothing can be sent before.
	if (e.kind == 'wan_down') { st.down ??= d.since ?? e.time; return; }
	let w;
	if (e.kind == 'wan_up') {
		st.down ??= down_before(e);
		if (!st.down) { delete st.down; return; }
		w = ['Internet is back', sprintf('It was down for %s.', length_text(max(1, e.time - st.down)))];
		delete st.down;
	} else w = describe(e.kind, d);
	if (!w) return;
	let key = e.kind + ' ' + (d.mac ?? d.from ?? d.port ?? '');
	// A device is new only once. Forgotten and back again, it waits for an answer again.
	if (!(e.kind in ['new_device', 'temp_over']) && now - (st.last[key] ?? 0) < COOLDOWN) return;
	st.last[key] = now;
	st.sent = filter(st.sent, (t) => now - t < 3600);
	if (length(st.sent) == PER_HOUR)
		w = ['More is going on', 'Too many alerts in one hour: the rest is only in the Doorman app.'];
	if (length(st.sent) > PER_HOUR) return;
	let m = { title: w[0], text: w[1], urgent: !!w[2], kind: e.kind, time: e.time };
	// Approve, 24 hours or block, right under it.
	if (e.kind in ['new_device', 'temp_over'] && d.mac && length(st.sent) < PER_HOUR && require('doorman.buttons').active(f)) {
		m.buttons = require('doorman.buttons').nonce(); m.mac = d.mac;
	}
	if (!m.buttons && f.on && length(st.sent) < PER_HOUR && require('doorman.buttons').menu_on(f)) {
		let rows = under(e.kind, d);
		if (rows) m.rows = rows;
		if (rows && e.kind == 'time_request') m.text = sprintf('%d minutes more internet. Answer here or in the Doorman app.', d.minutes ?? 0);
	}
	push(st.sent, now);
	push(st.queue, m);
	if (length(st.queue) > QUEUE) st.queue = slice(st.queue, -QUEUE);
}

// Called by the watcher every loop.
function tick() {
	let f = conf(core.cursor());
	if (!f.on || !SERVICES[f.service]) return;
	// Without a file nothing would be new the next time either.
	let st = load(), was = fs.stat(STATE) ? sprintf('%J', st) : '', now = core.now();

	let seq = core.seq();
	if (seq < st.seq) st.seq = 0;
	if (seq > st.seq) {
		let kinds = {};
		for (let g in EVENTS) if (g.id in f.events || (g.id == 'daily' && require('doorman.holiday').on())) for (let k in g.kinds) kinds[k] = true;
		for (let e in core.events(st.seq)) if (kinds[e.kind]) enqueue(st, e, e.data ?? {}, now, f);
		st.seq = seq;
	}
	for (let k, t in st.last) if (now - t > 3600) delete st.last[k];

	// The one being sent: did it arrive?
	if (st.job) {
		let line = fs.readfile(DONE);
		if (line != null || now - st.job > 60 || now < st.job) {
			let answer = core.parse_json(fs.readfile(JOB + '.out') ?? '', null), bad = outcome(f, line, JOB), n = st.queue[0]?.buttons;
			fs.unlink(DONE);
			delete st.job;
			if (n && !bad) require('doorman.buttons').sent(n, f.service == 'discordbot' ? require('doorman.discord').shape(answer) : answer);
			else if (n && bad.stop) require('doorman.buttons').drop(n);
			if (!bad || bad.stop || now - st.queue[0]?.time > KEEP_FOR) shift(st.queue);
			st.error = bad?.error ?? null;
			if (bad) { st.tries = (st.tries ?? 0) + 1; st.next = bad.stop ? now : now + (RETRY[st.tries - 1] ?? RETRY[-1]); }
			else { st.tries = 0; st.next = 0; st.ok = now; }
		}
	}
	if (!st.job && length(st.queue) && (now >= (st.next ?? 0) || (st.next ?? 0) - now > 3600) && require('doorman.system').wan_status().up) {
		st.job = now;
		fs.unlink(DONE);
		system(sprintf('( ( %s ) > %s.tmp; mv %s.tmp %s ) >/dev/null 2>&1 </dev/null &', command(request(f, router_name(), st.queue[0]), JOB), DONE, DONE, DONE));
	}
	if (sprintf('%J', st) != was) save(st);
}

// --- Settings ---

function status() {
	let f = conf(core.cursor()), st = core.read_json(STATE, {});
	return {
		on: f.on, service: f.service, has_url: !!length(f.url), has_token: !!length(f.token), has_chat: !!length(f.chat),
		// Enough to recognise it, without what gives it away.
		where: length(f.url) ? (match(f.url, /^https?:\/\/([^\/:@]+)/)?.[1] ?? '') : '',
		events: map(EVENTS, (e) => ({ id: e.id, title: e.title, note: e.note ?? null, on: e.id in f.events })),
		services: map(keys(SERVICES), (id) => ({ id, ...SERVICES[id] })),
		// Buttons under the alerts: on, whether this chat can have them, and what is wrong.
		buttons: f.buttons, buttons_ok: require('doorman.buttons').possible(f), menu: f.menu, big: f.big, quiet_until: f.quiet > core.now() ? f.quiet : 0,
		// What a Discord bot still needs on this router.
		discord_needs: require('doorman.discord').missing(),
		buttons_error: (f.on && f.buttons) || f.menu ? (require('doorman.buttons').error() ?? null) : null,
		error: f.on ? (st.error ?? null) : null, waiting: length(st.queue ?? []), last_ok: st.ok ?? 0,
	};
}

function check(f) {
	if (f.service == 'ntfy' && !match(f.url, /^https?:\/\/[^[:cntrl:] "\\\/]+(\/[^[:cntrl:] "\\]+)*\/[A-Za-z0-9_-]{1,64}\/?$/s))
		return 'the ntfy address looks like https://ntfy.sh/your-topic';
	if (f.service == 'discord' && !match(f.url, /^https:\/\/([a-z]+\.)?(discord|discordapp)\.com\/api\/(v[0-9]+\/)?webhooks\/[0-9]+\/[A-Za-z0-9_-]+(\?[A-Za-z0-9_=&-]+)?$/s))
		return 'copy the webhook link from Discord: Edit channel, Integrations, Webhooks';
	if (f.service == 'webhook' && !match(f.url, /^https?:\/\/[^[:cntrl:] "\\]+$/s)) return 'the address must start with https:// or http://';
	if (f.service == 'telegram') {
		if (!match(f.token, /^[0-9]+:[A-Za-z0-9_-]+$/s)) return 'the bot token looks like 123456:ABC-def, from @BotFather';
		if (!match(f.chat, /^(-?[0-9]+|@[A-Za-z0-9_]+)$/s)) return 'the chat ID is a number, or @name for a channel';
	}
	if (f.service == 'discordbot') {
		if (!match(f.token, /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/s)) return 'the bot token has two dots in it and comes from the page Bot in the Developer Portal';
		if (!match(f.chat, /^[1-9][0-9]{14,18}$/s)) return 'your user ID is a long number: in Discord turn on Developer Mode, then Copy User ID';
	}
	return null;
}

// f: { on, service, url, token, chat, events }, all optional. Empty secrets
// of the same service keep the old ones, and off keeps everything.
function set(f) {
	f ??= {};
	let c = core.cursor(), old = conf(c), n = { ...old };
	if ('service' in f) {
		if (!SERVICES[f.service]) return { error: 'pick a service' };
		let same = old.service == f.service, s = SERVICES[f.service];
		n.service = f.service;
		for (let k in ['url', 'token', 'chat']) {
			n[k] = trim('' + (f[k] ?? ''));
			if (length(n[k]) > 500 || match(n[k], /[[:cntrl:]]/)) return { error: 'that text is too long or has odd characters' };
			// A token goes only to the address it was entered for.
			if (!length(n[k]) && same && !(k == 'token' && length(f.url ?? ''))) n[k] = old[k];
			if (!(k in s.needs) && !(k in s.optional)) n[k] = '';
			if (k == 'url' && f.service == 'discord') n[k] = replace(n[k], /\/+(\?|$)/, '$1');
			if (k in s.needs && !length(n[k])) return { error: { url: 'enter the address', token: 'enter the token', chat: 'enter the chat ID' }[k] };
		}
		let bad = check(n);
		if (bad) return { error: bad };
		// The private chat has a number of its own.
		if (n.service != 'discordbot') n.dm = '';
		else if (match('' + (f.dm ?? ''), /^[1-9][0-9]{14,18}$/s)) n.dm = '' + f.dm;
		else if (!length(n.dm) || n.service != old.service || n.token != old.token || n.chat != old.chat) {
			let r = require('doorman.discord').open(n);
			if (r.error) return { error: r.http == 403 || r.http == 400 ? 'the bot can\'t write to you: add it to a server that you are in' : r.error };
			n.dm = r.dm;
		}
	}
	if ('events' in f) {
		if (type(f.events) != 'array') return { error: 'pick the alerts' };
		n.events = filter(map(EVENTS, (e) => e.id), (id) => id in f.events);
	}
	if ('on' in f) n.on = !!f.on;
	// Whoever gets the alerts may then decide about devices, so it isn't carried
	// over to another chat or bot (and needs the permission for it, users.uc).
	if (n.service != old.service || n.token != old.token || n.chat != old.chat || n.dm != old.dm) n.buttons = n.menu = n.big = false;
	if ('buttons' in f) {
		n.buttons = !!f.buttons;
		if (n.buttons && !require('doorman.buttons').possible(n)) return { error: 'buttons need Telegram and a private chat with the bot: a chat ID that is a plain number' };
	}
	if ('menu' in f) n.menu = !!f.menu;
	if ('big' in f) n.big = !!f.big;
	if (!n.menu) n.big = false;
	if (n.menu && !require('doorman.buttons').possible(n)) return { error: 'the menu needs Telegram and a private chat with the bot: a chat ID that is a plain number' };
	if (n.service == 'discordbot' && (f.buttons || f.menu)) {
		let need = require('doorman.discord').missing();
		if (length(need)) return { error: 'install this on the router first: ' + join(', ', need) };
	}
	if (n.on && !SERVICES[n.service]) return { error: 'pick a service first' };
	c.set('doorman', 'push', 'push');
	for (let k, v in { on: n.on ? '1' : '0', service: n.service, secret_url: n.url, token: n.token, secret_chat: n.chat, secret_dm: n.dm, buttons: n.buttons ? '1' : '', menu: n.menu ? '1' : '', big: n.big ? '1' : '' })
		if (length(v)) c.set('doorman', 'push', k, v); else c.delete('doorman', 'push', k);
	if ('events' in f) {
		c.set('doorman', 'push', 'chosen', '1');
		if (length(n.events)) c.set('doorman', 'push', 'event', n.events); else c.delete('doorman', 'push', 'event');
	}
	c.commit('doorman');
	// Another place, or on again: from now on, not what happened before.
	// Otherwise what waits is kept, and tried right away.
	if (n.on != old.on || n.service != old.service || n.url != old.url || n.token != old.token || n.chat != old.chat)
		save({ seq: core.seq(), queue: [], last: {}, sent: [] });
	else if ('service' in f) { let st = load(); st.next = 0; save(st); }
	return { ok: true };
}

// Something that sends these alerts was just turned on: they should come too.
function want(id) {
	let c = core.cursor(), f = conf(c);
	if (c.get('doorman', 'push', 'chosen') != '1' || id in f.events) return;
	c.set('doorman', 'push', 'event', [...f.events, id]);
	c.commit('doorman');
}

// No sound until then; 0: with sound again.
function quiet(until) {
	let c = core.cursor();
	c.set('doorman', 'push', 'push');
	if (until > core.now()) c.set('doorman', 'push', 'quiet_until', '' + int(until)); else c.delete('doorman', 'push', 'quiet_until');
	c.commit('doorman');
	return { ok: true };
}

// Sends one now and waits for the answer.
function test() {
	let f = conf(core.cursor());
	if (!SERVICES[f.service]) return { error: 'pick a service first' };
	let bad = outcome(f, core.sh(command(request(f, router_name(),
		{ kind: 'test', title: 'Test alert', text: 'Alerts from your router arrive here.', time: core.now() }), TEST)), TEST);
	if (bad) return { error: bad.error };
	// It works, so an earlier problem is over and what waits can go.
	let st = load();
	st.ok = core.now(); st.error = null; st.tries = 0; st.next = 0;
	save(st);
	return { ok: true };
}

return { tick, status, set, want, quiet, test, length_text, size_text, describe, request, conf, command, outcome };
