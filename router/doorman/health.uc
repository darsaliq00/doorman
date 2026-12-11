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
const ALERT_LOSS = 3;        // lost pings out of 60 that count as a bad minute
const ALERT_MINUTES = 2;     // bad minutes in a row before alerting

// Ping both targets once a second for a minute; returns loss and latency.
function sample_minute() {
	let gw = system_mod.wan_status().gateway;
	if (!gw || gw == '0.0.0.0') gw = '';
	let script = core.RUN + '/hp.sh';
	core.ensure_dir(core.RUN);
	fs.writefile(script, `
for t in ${gw ? gw : '-'} 1.1.1.1; do
  [ "$t" = "-" ] && { echo "isp 0 0 0 0"; continue; }
  ( ping -c 60 -i 1 -W 1 $t 2>/dev/null | awk -v n=$( [ $t = 1.1.1.1 ] && echo net || echo isp ) '
      /bytes from/ { split($0,a,"time="); v=a[2]+0; s+=v; if(v>m)m=v; r++ }
      END { printf "%s %d %d %.1f %.1f\\n", n, 60, r, (r? s/r : 0), m }' ) &
done
wait`);
	let out = core.sh('sh ' + script);
	let res = { time: core.now(), isp: null, net: null, every: core.small() ? SMALL_EVERY : 1 };
	for (let line in split(out, '\n')) {
		let f = split(trim(line), ' ');
		if (length(f) == 5)
			res[f[0]] = { lost: +f[1] - +f[2], avg: +f[3], max: +f[4], sent: +f[1] };
	}
	if (!gw) res.isp = null;
	return res;
}

function record(m) {
	core.ensure_dir(core.RUN);
	let f = fs.open(LOG, 'a');
	f.write(sprintf('%J\n', m));
	f.close();
	let lines = split(trim(fs.readfile(LOG) ?? ''), '\n');
	let k = keep();
	if (length(lines) > k + (core.small() ? 20 : 200)) fs.writefile(LOG, join('\n', slice(lines, -k)) + '\n');

	// Alert after ALERT_MINUTES bad minutes in a row; all-clear after recovery.
	let st = core.read_json(STATE, {});
	let lost = max(m.isp?.lost ?? 0, m.net?.lost ?? 0);
	st.bad = lost >= ALERT_LOSS ? (st.bad ?? 0) + 1 : 0;
	if (st.bad >= ALERT_MINUTES && !st.alerting) {
		st.alerting = true;
		core.event('isp_loss', { isp_lost: m.isp?.lost, net_lost: m.net?.lost, of: 60 });
	} else if (st.bad == 0 && st.alerting) {
		st.alerting = false;
		core.event('isp_ok', {});
	}
	core.write_json(STATE, st);
}

function run() {
	let ts_n = 0;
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
	let n = length(h), isp_lost = 0, net_lost = 0, sent = 0, bad = 0, worst = null, sum = 0, cnt = 0;
	for (let m in h) {
		let il = m.isp?.lost ?? 0, nl = m.net?.lost ?? 0;
		isp_lost += il; net_lost += nl; sent += 60;
		if (max(il, nl) >= ALERT_LOSS) bad++;
		if (!worst || max(il, nl) > max(worst.isp?.lost ?? 0, worst.net?.lost ?? 0)) worst = m;
		if (m.net?.avg) { sum += m.net.avg; cnt++; }
	}
	return {
		minutes: n, gateway: system_mod.wan_status().gateway ?? '',
		isp_loss_pct: sent ? isp_lost * 100.0 / sent : 0,
		net_loss_pct: sent ? net_lost * 100.0 / sent : 0,
		bad_minutes: bad, avg_ping: cnt ? sum / cnt : null, worst,
		alerting: core.read_json(STATE, {}).alerting ?? false,
	};
}

return { run, history, summary };
