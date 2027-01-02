// Doorman people: who may use the app on this router, and what they may do.
//
//   owner   the token made at install (doorman pair). Everything, including
//           inviting and removing people and giving them permissions.
//   admin   everything except managing people.
//   helper  day-to-day things: devices, limits, guest WiFi, tests.
//   viewer  look only: status, devices, health, alerts. No changes, no WiFi
//           passwords, no LuCI.
//   custom  exactly the permissions the owner picked.
//
// Each person has their own token in /etc/config/doorman (config user), so
// one can be removed without changing anyone else's.
//
// Only the owner manages people: someone who could give permissions could
// give themselves all of them.
'use strict';

let core = require('doorman.core');

// What the owner can allow. The apps show this list as it is, so a permission
// added here needs no new app. strong: amounts to full control of the router.
const PERMS = [
	{ id: 'devices', title: 'Approve and block devices', text: 'Also rename, forget and wake them, and turn protection on or off' },
	{ id: 'limits', title: 'Pause and limit devices', text: 'Bedtimes, time, speed and data limits, blocked sites, family profiles' },
	{ id: 'guest', title: 'Guest WiFi', text: 'On and off, timer, name, password and login page' },
	{ id: 'tests', title: 'Tests', text: 'Speed test, lag test, ping and open port check' },
	{ id: 'wifi', title: 'WiFi settings', text: 'Names, passwords, channels, mesh. A mistake can take every device offline' },
	{ id: 'restart', title: 'Restart and lights', text: 'Restart the router or its WiFi, turn its lights on or off' },
	{ id: 'adblock', title: 'Ad blocking', text: 'Set up, pause and change AdGuard Home' },
	{ id: 'internet', title: 'Internet and home network', text: 'Internet connection, VPN, ports, addresses, networks, SQM and game mode' },
	{ id: 'logs', title: 'Logs', text: 'System log, live connections and diagnostics' },
	{ id: 'sites', title: 'Sites people use', text: 'The top sites and the timeline of every device, and counting them on or off' },
	{ id: 'software', title: 'Store', text: 'Install, update and remove packages' },
	{ id: 'system', title: 'Firmware and backups', text: 'Also schedules, USB sharing, the outage log and alerts sent by the router. A backup holds every password', strong: true },
	{ id: 'terminal', title: 'Terminal and LuCI', text: 'Root on the router', strong: true },
	{ id: 'doorman', title: 'Package files and web address', text: 'Install a package from a file, allow package updates, open the web app away from home', strong: true },
];
const ALL = map(PERMS, (p) => p.id);

const ROLES = {
	viewer: { title: 'Viewer', text: 'Can look, can\'t change anything', perms: [] },
	helper: { title: 'Helper', text: 'Devices, limits, guest WiFi and tests', perms: ['devices', 'limits', 'guest', 'tests'] },
	admin: { title: 'Admin', text: 'Everything except people and the sites others use', perms: filter(ALL, (p) => !(p in ['sites', 'doorman'])) },
};

const OWNER = { id: 'owner', name: 'Owner', role: 'owner', perms: ALL };

// A person from their settings. Helpers and custom ones are saved as viewers
// with their access next to it: a Doorman from before permissions, which
// allows everything to a role it doesn't know, then only lets them look.
function person(id, s) {
	let role = s.access ?? s.role ?? 'viewer';
	let given = type(s.perm) == 'array' ? s.perm : s.perm ? [s.perm] : [];
	return { id, name: s.name ?? '', role, perms: role == 'custom' ? filter(ALL, (p) => p in given) : ROLES[role]?.perms ?? [] };
}

// Save what someone may do. Returns an error text or null.
function save_access(c, id, role, perms) {
	if (role == 'custom') {
		if (type(perms) != 'array') return 'choose the permissions';
		for (let p in perms) if (!(p in ALL)) return 'no such permission: ' + p;
	} else if (!ROLES[role]) return 'role must be admin, helper, viewer or custom';
	c.set('doorman', id, 'role', role == 'admin' ? 'admin' : 'viewer');
	if (role in ['helper', 'custom']) c.set('doorman', id, 'access', role);
	else c.delete('doorman', id, 'access');
	c.delete('doorman', id, 'perm');
	if (role == 'custom' && length(perms)) c.set('doorman', id, 'perm', filter(ALL, (p) => p in perms));
	return null;
}

function rand_hex(bytes) {
	return trim(core.sh(sprintf("head -c %d /dev/urandom | hexdump -v -e '1/1 \"%%02x\"'", bytes)));
}

function list() {
	let out = [OWNER];
	core.cursor().foreach('doorman', 'user', (s) => {
		push(out, { ...person(s['.name'], s), created: +(s.created ?? 0) });
	});
	return out;
}

// For the People page: everyone, and what can be allowed.
function page() {
	return { users: list(), permissions: PERMS, roles: map(keys(ROLES), (r) => ({ id: r, ...ROLES[r] })) };
}

// Who sent this request (from its Bearer token), or null.
function from_token(token) {
	if (!length(token ?? '')) return null;
	let c = core.cursor();
	if (token === c.get('doorman', 'main', 'token')) return OWNER;
	let who = null;
	c.foreach('doorman', 'user', (s) => {
		if (!who && length(s.token ?? '') && s.token === token)
			who = person(s['.name'], s);
	});
	return who;
}

// A person by their id ('owner' or a user section), or null if removed.
function by_id(id) {
	if (id == 'owner') return OWNER;
	let c = core.cursor();
	if (!match('' + id, /^u_[0-9a-f]+$/s) || c.get('doorman', id) != 'user') return null;
	return person(id, c.get_all('doorman', id));
}

function router_name() {
	return trim(core.sh('uci -q get system.@system[0].hostname')) || 'Router';
}

function pair_url(token) {
	// ipaddr may be a list of "192.168.1.1/24" (OpenWrt 25) or a plain address.
	let lan = core.cursor().get('network', 'lan', 'ipaddr') ?? '';
	if (type(lan) == 'array') lan = lan[0] ?? '';
	let ip = trim(core.sh('tailscale ip -4 2>/dev/null | head -1')) || replace(lan, /\/.*/, '');
	let enc = (s) => replace(s, /[^A-Za-z0-9._~-]/g, (ch) => sprintf('%%%02X', ord(ch)));
	return sprintf('doorman://pair?u=%s&t=%s&n=%s', enc('http://' + ip + ':8099'), token, enc(router_name()));
}

function add(name, role, perms) {
	name = trim('' + (name ?? ''));
	if (!length(name) || length(name) > 40) return { error: 'give a name (up to 40 characters)' };
	let c = core.cursor();
	let id = 'u_' + rand_hex(4);
	let token = rand_hex(24);
	c.set('doorman', id, 'user');
	c.set('doorman', id, 'name', name);
	let e = save_access(c, id, role, perms);
	if (e) return { error: e };          // nothing is written without the commit
	c.set('doorman', id, 'token', token);
	c.set('doorman', id, 'created', '' + core.now());
	c.commit('doorman');
	return { ok: true, id, name, role, token, pair_url: pair_url(token) };
}

// Change what someone may do, or their name. Counts from their next request;
// their app stays connected.
function set(id, f) {
	let c = core.cursor();
	if (!match('' + id, /^u_[0-9a-f]+$/s) || c.get('doorman', id) != 'user') return { error: 'no such person' };
	if ('name' in f) {
		let name = trim('' + (f.name ?? ''));
		if (!length(name) || length(name) > 40) return { error: 'give a name (up to 40 characters)' };
		c.set('doorman', id, 'name', name);
	}
	if ('role' in f) {
		let e = save_access(c, id, f.role, f.perms);
		if (e) return { error: e };
	}
	c.commit('doorman');
	return { ok: true, ...by_id(id) };
}

function del(id) {
	let c = core.cursor();
	if (c.get('doorman', id) != 'user') return { error: 'no such person' };
	let name = c.get('doorman', id, 'name');
	c.delete('doorman', id);
	c.commit('doorman');
	return { ok: true, name };
}

// What an API action needs: a permission, or any one of a list. An action
// that isn't here is the owner's, so a new one is never open by accident.
const NEEDS = {};
function need(p, actions) { for (let a in split(actions, ' ')) NEEDS[a] = p; }
need('devices', 'odd_set dhcp_watch_set dhcp_look presence_set approve unapprove block forget rename device_move mac_add mac_bulk wifi_block enforce wake smart_find smart_turn smart_timer smart_rule_add smart_rule_del smart_forget');
need('limits', 'family_add family_set family_del bonus ask_set ask_answer offload_off');
need('guest', 'visits_clear guest_setup guest_enable guest_rotate portal_set portal_kick');
need('tests', 'speeds_set ping traceroute speedtest bloat_test ports_scan');
need('wifi', 'only_wifi night_channel_set wifi_set wifi_adopt wifikeys_set wifikey_add wifikey_set wifikey_del radio_set wifi_scan wifi_steer_set mesh_setup mesh_remove mesh_link mesh_link_close mesh_profile mesh_node_add mesh_node_del');
need(['restart', 'wifi'], 'wifi_restart');
need(['restart', 'internet'], 'wan_reconnect');
need('restart', 'reboot led_set lights port_lights rgb_set');
need('adblock', 'adguard_login adguard_setup adguard_dns adguard_set adguard_filter adguard_refresh adguard_rule adguard_web');
need('internet', 'page_open page_close lan_set fixed_add fixed_del forward_add forward_set forward_del cast_set ddns_set sqm_set game_set game_gamers failover_set wan_set ' +
	'iface_action iface_edit iface_add iface_delete device_edit uplink_scan uplink_set network_access network_vpn network_add network_delete ' +
	'jack_set jack_restart jack_blink switch_set dns_set vpn_add vpn_set vpn_delete mode_set dhcp_server vlan_add vlan_edit vlan_delete');
need('logs', 'diagnostics');
need('sites', 'sites_set timeline_set');
need('software', 'install pkg_install pkg_remove pkg_update pkg_refresh pkg_cancel');
need('system', 'bill_set service_act firmware_upgrade backup restore schedule_add schedule_del schedule_set usb_share usb_tv load_add load_stop load_del outages_set outages_clear push_set push_test');
need('terminal', 'terminal terminal_stop luci_session');
need('doorman', 'pkg_upload pkg_updates_set remote_set');
// Keeping a change after it worked, for everyone who can make one; undo looks
// at the change itself (audit.uc).
need(ALL, 'confirm undo');

// Looking is open to everyone, except this.
const READS = { page_look: 'internet', loads: 'system', rooms: 'owner', room_find: 'owner', services: 'system', users: 'owner', relays: 'owner', wifi_profile: 'wifi', syslog: 'logs', conns: 'logs', push: 'system', timeline: 'sites', ports: ['logs', 'tests'] };

function has(who, p) {
	if (who.role == 'owner') return true;
	return type(p) == 'array' ? length(filter(p, (x) => x in who.perms)) > 0 : p in who.perms;
}

// Everything an action needs, as a list. Settings of a device are split up;
// without a body (null) it's what any of them could need.
function needs(action, b) {
	// Guest passes are for whoever looks after the guest WiFi.
	if (b && ((action in ['wifikeys_set', 'wifikey_add'] && b.net == 'guest') || (action == 'wifikey_del' && require('doorman.wifikeys').net_of(b.id) == 'guest'))) return ['guest'];
	// Buttons in Telegram or Discord decide about devices.
	// The menu can do a bit of everything, so only the owner hands it out.
	if (action == 'push_set' && (b?.set?.menu || b?.set?.big)) return ['owner'];
	if (action == 'push_set' && b?.set?.buttons) return ['system', 'devices'];
	// Turns the guest WiFi off, and decides about new devices.
	if (action == 'holiday_set') return ['devices', 'guest'];
	if (action != 'device_set') return [NEEDS[action] ?? 'owner'];
	let out = {};
	for (let f in (b ? keys(b) : ['name', 'paused', 'vpn']))
		if (f != 'mac') out[f in ['name', 'presence', 'kind', 'only'] ? 'devices' : f == 'vpn' ? 'internet' : 'limits'] = true;
	return length(out) ? keys(out) : ['devices'];
}

// What children do isn't for everyone who may look: events without what this
// person may not see.
const EVENT_NEEDS = { visitor: 'guest', new_app: 'sites', app_used: ['limits', 'sites'], time_used: ['limits', 'sites'], night_use: ['limits', 'sites'], vpn_likely: ['limits', 'sites'] };
function weekly(who, r) {
	if (has(who, 'sites')) return r;
	return { ...r, children: has(who, 'limits') ? map(r.children ?? [], (c) => ({ ...c, apps: [] })) : [] };
}
function events(who, list) {
	return map(filter(list, (e) => !EVENT_NEEDS[e.kind] || has(who, EVENT_NEEDS[e.kind])),
		(e) => e.kind == 'weekly_report' ? { ...e, data: weekly(who, e.data) } : e);
}
function family(who, r) {
	if (has(who, ['limits', 'sites'])) return r;
	for (let p in r.profiles ?? []) { delete p.used; for (let a in p.time?.apps ?? []) delete a.used; }
	return r;
}

// Why this person may not do this, or null when they may.
function refusal(who, action, method, q, b) {
	let list;
	if (method != 'GET') list = needs(action, b);
	else if (action in ['wifi', 'wifikeys'] && q.reveal == '1') list = [['wifi', 'guest']];
	else list = READS[action] ? [READS[action]] : [];
	for (let p in list) {
		if (has(who, p)) continue;
		if (p == 'owner') return 'only the owner can do this';
		if (!length(who.perms)) return 'view only: ask the owner to make this change';
		let id = type(p) == 'array' ? p[0] : p;
		return sprintf('not allowed: ask the owner for the permission "%s"', filter(PERMS, (x) => x.id == id)[0].title);
	}
	return null;
}

return { list, page, from_token, by_id, add, set, del, has, needs, refusal, weekly, events, family, pair_url, router_name };
