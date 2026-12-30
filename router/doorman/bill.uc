// Doorman bill: the internet bill shared out by how much data each person used.
//
// The owner says what it costs, on which day a new month starts, and which
// devices belong to whom. A part of the bill can be the same for everyone (the
// line costs money even unused); the rest goes by data. Devices that belong to
// nobody (the TV, the cameras) count for nobody.
//
// The amounts of data are the history's (history.uc), so this looks back two
// months at most.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = '/etc/doorman/bill.json';
const MAX_PEOPLE = 12;

function clean(x, n) { return substr(trim(replace('' + (x ?? ''), /[[:cntrl:]]+/g, ' ')), 0, n); }

function conf() {
	let f = core.read_json(FILE, null) ?? {};
	return { cents: int(f.cents ?? 0), currency: f.currency ?? '', day: int(f.day ?? 1) || 1, same: int(f.same ?? 50), people: f.people ?? [] };
}

// "499", "49.90" or "49,90" as cents; null when it isn't an amount.
function cents(x) {
	let m = match(trim('' + (x ?? '')), /^([0-9]{1,7})([.,]([0-9]{1,2}))?$/s);
	if (!m) return null;
	let c = m[3] ?? '';
	return +m[1] * 100 + (length(c) == 1 ? +c * 10 : +(c || 0));
}

// f: { amount, currency, day, same, people: [{ name, macs }] } (missing keys stay)
function set(f) {
	f ??= {};
	let b = conf();
	if ('amount' in f) {
		let c = cents(f.amount);
		if (c == null) return { error: 'the amount has to be a number, like 49.90' };
		b.cents = c;
	}
	if ('currency' in f) b.currency = clean(f.currency, 5);
	if ('day' in f) {
		if (!match('' + f.day, /^[0-9]{1,2}$/s) || +f.day < 1 || +f.day > 28) return { error: 'the month can start on day 1 to 28' };
		b.day = +f.day;
	}
	if ('same' in f) {
		if (!match('' + f.same, /^[0-9]{1,3}$/s) || +f.same > 100) return { error: 'the part that is the same for everyone is 0 to 100 percent' };
		b.same = +f.same;
	}
	if ('people' in f) {
		if (type(f.people) != 'array' || length(f.people) > MAX_PEOPLE) return { error: 'at most ' + MAX_PEOPLE + ' people' };
		let out = [], taken = {}, norm = require('doorman.devices').norm_mac;
		for (let p in f.people) {
			let name = clean(p?.name, 30), macs = [];
			if (!length(name)) return { error: 'everyone needs a name' };
			if (length(filter(out, (o) => lc(o.name) == lc(name)))) return { error: name + ' is there twice' };
			// A device belongs to one person: the first who has it.
			for (let m in (type(p.macs) == 'array' ? p.macs : [])) {
				m = norm(m);
				if (m && !taken[m]) { taken[m] = true; push(macs, m); }
			}
			push(out, { name, macs });
		}
		b.people = out;
	}
	core.ensure_dir('/etc/doorman');
	core.write_json(FILE, b);
	fs.chmod(FILE, 0600);
	return { ok: true };
}

// The month that began back months ago, as noon of its first and last day.
function month(now, day, back) {
	let l = localtime(now), y = l.year, m = l.mon - (l.mday < day ? 1 : 0) - back;
	let noon = (y, m, d) => {
		while (m < 1) { m += 12; y--; }
		while (m > 12) { m -= 12; y++; }
		return timelocal({ year: y, mon: m, mday: d, hour: 12, min: 0, sec: 0, isdst: -1 });
	};
	return { from: noon(y, m, day), to: noon(y, m + 1, day) - 86400 };
}

// Shares of a sum by weight, to the cent: what rounding leaves over goes to
// those who lost the most by it, so the parts always add up.
function share(sum, weights) {
	let all = 0.0, out = [], left = sum, rest = [];
	for (let w in weights) all += w;
	for (let i, w in weights) {
		let x = all > 0 ? 1.0 * sum * w / all : 1.0 * sum / length(weights), c = int(x);
		push(out, c); push(rest, { i, r: x - c }); left -= c;
	}
	rest = sort(rest, (a, b) => b.r - a.r || a.i - b.i);
	for (let k = 0; k < left && k < length(rest); k++) out[rest[k].i]++;
	return out;
}

// back: 0 this month so far, 1 the one before.
function status(back) {
	back = back == 1 ? 1 : 0;
	let b = conf(), H = require('doorman.history'), now = core.now(), m = month(now, b.day, back);
	let out = { cents: b.cents, currency: b.currency, day: b.day, same: b.same, back, from: H.day_key(m.from), to: H.day_key(m.to), people: [], others: [] };
	let use = H.between(out.from, out.to);
	if (!use.available) return { ...out, available: false, small: !!use.small, people: map(b.people, (p) => ({ ...p, used: 0, cents: 0 })) };
	let whose = {};
	for (let i, p in b.people) for (let mac in p.macs) whose[mac] = i;
	let used = map(b.people, () => 0), names = {};
	for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname || d.mac;
	for (let mac, n in use.used) {
		if (whose[mac] != null) used[whose[mac]] += n;
		else if (n > 0) push(out.others, { mac, name: names[mac] ?? mac, used: n });
	}
	out.others = sort(out.others, (a, b) => b.used - a.used);
	// Everybody's part first, then the rest by data.
	let same = int(b.cents * b.same / 100), one = length(used) ? share(same, map(used, () => 1)) : [], by = length(used) ? share(b.cents - same, used) : [];
	out.people = map(b.people, (p, i) => ({ ...p, used: used[i], cents: one[i] + by[i] }));
	return { ...out, available: true, since: use.since };
}

return { status, set, month, share, cents };
