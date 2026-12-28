// Doorman connection health: once a minute, how many pings to the ISP's
// gateway and to the internet were lost, and how fast they answered.
// Raises isp_loss / isp_ok events so the app can alert, and keeps 48 hours
// of minutes for graphs and the report for the ISP.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let system_mod = require('doorman.system');

const LOG = core.RUN + '/health.jsonl';
const STATE = core.RUN + '/health.state';
const KEEP = 2880;           // minutes (48 h)
const SMALL_EVERY = 5;       // small-router mode: one sample minute in five
const SMALL_KEEP = 144;      // samples (12 h)

function keep() { return core.small() ? SMALL_KEEP : KEEP; }
const PINGS = 60;            // a minute, one a second
const ALERT_LOSS = 3;        // lost pings out of 60 that count as a bad minute
const ALERT_MINUTES = 2;     // bad minutes in a row before alerting
const CLEAR_MINUTES = 5;     // good minutes in a row before the all-clear

// Does the internet answer anything but pings? These pages are made for that
// question: no content, any number of visitors.
function web_ok() {
	for (let url in ['https://cp.cloudflare.com/generate_204', 'https://www.gstatic.com/generate_204']) {
		let rc = system('uclient-fetch -q -s -T 5 ' + url + ' >/dev/null 2>&1');
		if (rc == 0 || rc == 8) return true;      // 8: it answered, with an error page
	}
	return false;
}

// Ping the ISP's gateway and the internet once a second for a minute.
// isp, net: { lost, sent, avg, max }, or null when it can't be measured here.
function sample_minute() {
	let gw = system_mod.wan_status().gateway;
	if (!gw || gw == '0.0.0.0') gw = '';
	let script = core.RUN + '/hp.sh';
	core.ensure_dir(core.RUN);
	fs.writefile(script, `
for t in ${gw} ${join(' ', core.PING_TARGETS)}; do
  ( ping -c ${PINGS} -i 1 -W 1 $t 2>/dev/null | awk -v t=$t '
      /bytes from/ { split($0,a,"time="); v=a[2]+0; s+=v; if(v>m)m=v; r++ }
      END { printf "%s %d %.1f %.1f\\n", t, r, (r? s/r : 0), m }' ) &
done
wait`);
	let got = {};
	for (let line in split(core.sh('sh ' + script), '\n')) {
		let f = split(trim(line), ' ');
		if (length(f) == 4)
			got[f[0]] = { lost: PINGS - +f[1], avg: +f[2], max: +f[3], sent: PINGS };
	}
	// Lost on the line is what's lost to every address. The times are those of
	// the first address that answers, so the graph doesn't jump between them.
	let seen = filter(map(core.PING_TARGETS, (t) => got[t]), (r) => r);
	let net = filter(seen, (r) => r.lost < r.sent)[0] ?? seen[0];
	if (net) net.lost = min(...map(seen, (r) => r.lost));

	// Not one answer: there is no internet, or the provider lets no pings
	// through. Then there's nothing to count, but the connection works.
	let works = net && net.lost < net.sent;
	if (!works && web_ok()) { works = true; net = null; }

	// Everything passes the gateway. Pings that only the gateway itself didn't
	// answer weren't lost on the line: many gateways are slow to answer pings
	// when busy, or never do.
	let isp = gw ? got[gw] : null;
	if (isp && works) {
		if (isp.lost == isp.sent) isp = null;
		else if (net) isp.lost = min(isp.lost, net.lost);
	}
	// For the outage log: did anything answer in this minute?
	try { require('doorman.outages').measured(!!works, net?.lost ?? 0); } catch (e) {}
	if (net?.avg) try { require('doorman.weekly').ping(net.avg); } catch (e) {}
	return { time: core.now(), isp, net, every: core.small() ? SMALL_EVERY : 1 };
}

// Pings lost in one sample: to the internet, or only as far as the gateway
// when that is all that can be measured.
function lost(m) { return m.net?.lost ?? m.isp?.lost ?? 0; }

function record(m) {
	core.ensure_dir(core.RUN);
	let f = fs.open(LOG, 'a');
	f.write(sprintf('%J\n', m));
	f.close();
	let lines = split(trim(fs.readfile(LOG) ?? ''), '\n');
	let k = keep();
	if (length(lines) > k + (core.small() ? 20 : 200)) fs.writefile(LOG, join('\n', slice(lines, -k)) + '\n');

	// Alert after ALERT_MINUTES bad minutes in a row, all-clear after
	// CLEAR_MINUTES good ones: a line that is bad every few minutes is still bad.
	let st = core.read_json(STATE, {});
	if (lost(m) >= ALERT_LOSS) { st.bad = (st.bad ?? 0) + 1; st.good = 0; }
	else { st.bad = 0; st.good = (st.good ?? 0) + (m.every ?? 1); }
	if (st.bad >= ALERT_MINUTES && !st.alerting) {
		st.alerting = true;
		core.event('isp_loss', { isp_lost: m.isp?.lost, net_lost: m.net?.lost, of: PINGS });
	} else if (st.good >= CLEAR_MINUTES && st.alerting) {
		st.alerting = false;
		core.event('isp_ok', {});
	}
	core.write_json(STATE, st);
}

function run() {
	let ts_n = 0;
	// The main router measures the line; a switch has no use for it.
	while (require('doorman.mode').status().mode == 'switch') sleep(600000);
	while (true) {
		// While the internet connection is down (or still coming up after a
		// boot), pings can't answer: that's an outage, not packet loss, and
		// counting it made the health look bad for minutes after every restart.
		let w = system_mod.wan_status();
		if (!w.up) { system('sleep 10'); continue; }
		let m = sample_minute();
		let w2 = system_mod.wan_status();
		if (!w2.up || (w2.uptime ?? 0) < 65) continue;   // the connection went down or restarted during the minute
		record(m);
		// Every 10 minutes: Tailscale signed in but without its address on
		// tailscale0 cuts the app off; a restart puts it back.
		if (++ts_n % 10 == 0) {
			let t = require('doorman.report').ts_addr(true);
			if (t?.fixed) core.event('selfcheck', { fixed: ['restarted Tailscale: it had no address, so the app could not reach the router'], failed: [] });
		}
		if (core.small()) system(sprintf('sleep %d', (SMALL_EVERY - 1) * 60));
	}
}

function history(minutes) {
	let lines = split(trim(fs.readfile(LOG) ?? ''), '\n');
	minutes = min(max(int(minutes ?? 180), 10), KEEP);
	// In small-router mode each sample stands for SMALL_EVERY minutes.
	let n = core.small() ? min(int((minutes + SMALL_EVERY - 1) / SMALL_EVERY), SMALL_KEEP) : minutes;
	return map(filter(slice(lines, -n), (l) => length(l)), (l) => json(l));
}

// Summary used for the in-app health card and the report for the ISP.
function summary(hours) {
	let h = history((hours ?? 24) * 60);
	let n = length(h), isp_lost = 0, isp_n = 0, net_lost = 0, net_n = 0, bad = 0, worst = null, sum = 0, cnt = 0;
	for (let m in h) {
		if (m.isp) { isp_lost += m.isp.lost; isp_n++; }
		if (m.net) { net_lost += m.net.lost; net_n++; }
		if (lost(m) >= ALERT_LOSS) bad++;
		if (!worst || lost(m) > lost(worst)) worst = m;
		if (m.net?.avg) { sum += m.net.avg; cnt++; }
	}
	return {
		// isp_minutes, net_minutes: how many of them could be measured (0: it answers no pings).
		minutes: n, isp_minutes: isp_n, net_minutes: net_n, gateway: system_mod.wan_status().gateway ?? '',
		isp_loss_pct: isp_n ? isp_lost * 100.0 / (isp_n * PINGS) : 0,
		net_loss_pct: net_n ? net_lost * 100.0 / (net_n * PINGS) : 0,
		bad_minutes: bad, avg_ping: cnt ? sum / cnt : null, worst,
		alerting: core.read_json(STATE, {}).alerting ?? false,
	};
}

return { run, history, summary };
