// Doorman open port check: which devices at home offer services that are
// risky when anyone can reach them, and which ports are open to the internet.
// It only tries to connect, and only to this home's own devices.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

// port: [service, what to do]. high: how bad it is on a home network.
const RISKY = {
	'21':    { name: 'FTP file sharing', high: true, why: 'Passwords and files travel unprotected. Turn it off, or use SFTP.' },
	'23':    { name: 'Telnet', high: true, why: 'An old remote login without encryption, and how most smart-device malware gets in. Turn it off.' },
	'2323':  { name: 'Telnet', high: true, why: 'An old remote login without encryption, and how most smart-device malware gets in. Turn it off.' },
	'445':   { name: 'Windows file sharing', high: false, why: 'Normal on a PC or storage box at home. Use a password, and never open it to the internet.' },
	'554':   { name: 'Camera stream (RTSP)', high: false, why: 'Make sure the camera has its own password, not the one it came with.' },
	'1433':  { name: 'SQL Server database', high: true, why: 'Databases should only answer their own computer.' },
	'3306':  { name: 'MySQL database', high: true, why: 'Databases should only answer their own computer.' },
	'3389':  { name: 'Remote Desktop', high: false, why: 'Fine at home with a strong password. Never open it to the internet.' },
	'5432':  { name: 'PostgreSQL database', high: true, why: 'Databases should only answer their own computer.' },
	'5555':  { name: 'Android debugging (ADB)', high: true, why: 'Anyone at home can control this device. Turn off wireless or network debugging.' },
	'5900':  { name: 'VNC remote control', high: true, why: 'Often without encryption. Use a strong password, or turn it off.' },
	'6379':  { name: 'Redis database', high: true, why: 'It usually has no password. It should only answer its own computer.' },
	'9200':  { name: 'Elasticsearch', high: true, why: 'It usually has no password. It should only answer its own computer.' },
	'27017': { name: 'MongoDB database', high: true, why: 'It should only answer its own computer.' },
};
const MAX_DEVICES = 60;
const LAST = core.RUN + '/ports.json';

function private_ip(ip) { return !!match(ip ?? '', /^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9.]+$/s); }

// Connect to every port of every address, some devices at a time, and see
// which connections come up. ip -> [ports].
// want: other ports than the risky ones.
function probe(ips, want) {
	let ports = join(' ', want ?? keys(RISKY)), out = {}, batch = core.small() ? 3 : 10;
	if (want) batch = max(1, int((core.small() ? 15 : 40) / length(want)));
	for (let i = 0; i < length(ips); i += batch) {
		let some = slice(ips, i, i + batch);
		// "sleep |" keeps nc's input open, so a silent service stays connected.
		let txt = core.sh(`pids=
for ip in ${join(' ', some)}; do for p in ${ports}; do
  sleep 3 </dev/null 2>/dev/null | nc $ip $p >/dev/null 2>&1 &
  pids="$pids $!"
done; done
sleep 2
netstat -tn 2>/dev/null | awk '$6 == "ESTABLISHED" || $6 == "CLOSE_WAIT" { print "open", $5 }'
kill $pids 2>/dev/null
wait 2>/dev/null`);
		for (let line in split(txt, '\n')) {
			let m = match(line, /^open (::ffff:)?([0-9.]+):([0-9]+)$/s);
			if (!m || !(m[2] in some) || !(want ? +m[3] in want : RISKY[m[3]])) continue;
			out[m[2]] ??= {};
			out[m[2]][m[3]] = true;
		}
	}
	for (let ip in keys(out)) out[ip] = sort(keys(out[ip]), (a, b) => +a - +b);
	return out;
}

// Port forwards that are on: these are open to the whole internet.
function forwards(names) {
	let out = [];
	core.cursor().foreach('firewall', 'redirect', (s) => {
		if (s.enabled == '0' || (s.target ?? 'DNAT') != 'DNAT' || (s.src ?? 'wan') != 'wan' || !s.dest_ip) return;
		let to = '' + (s.dest_port ?? s.src_dport ?? '');
		push(out, { name: s.name ?? '', port: '' + (s.src_dport ?? ''), ip: s.dest_ip, to, device: names[s.dest_ip] ?? s.dest_ip, risky: RISKY[to]?.name ?? null });
	});
	return out;
}

function scan() {
	let names = {}, ips = [], macs = {}, self = core.cursor().get('network', 'lan', 'ipaddr') ?? '';
	self = replace(type(self) == 'array' ? (self[0] ?? '') : self, /\/.*/, '');
	for (let d in require('doorman.devices').list()) {
		if (!private_ip(d.ip)) continue;
		names[d.ip] = d.name || d.hostname || d.mac;
		macs[d.ip] = d.mac;
		if (d.online && d.ip != self && length(ips) < MAX_DEVICES && !(d.ip in ips)) push(ips, d.ip);
	}
	let found = probe(ips), devices = [];
	for (let ip in ips) {
		if (!found[ip]) continue;
		push(devices, { ip, mac: macs[ip], name: names[ip], ports: map(found[ip], (p) => ({ port: +p, ...RISKY[p] })) });
	}
	let r = { time: core.now(), checked: length(ips), devices, forwards: forwards(names) };
	core.ensure_dir(core.RUN);
	core.write_json(LAST, r);
	return r;
}

function last() { return core.read_json(LAST, null) ?? { time: 0 }; }

return { scan, last, probe };
