// Doorman people: who may use the app on this router, and what they may do.
//
//   owner   the token made at install (doorman pair). Everything, including
//           inviting and removing people.
//   admin   everything except managing people.
//   viewer  look only: status, devices, health, alerts. No changes, no WiFi
//           passwords, no LuCI.
//
// Each person has their own token in /etc/config/doorman (config user), so
// one can be removed without changing anyone else's.
'use strict';

let core = require('doorman.core');

const ROLES = ['admin', 'viewer'];

function rand_hex(bytes) {
	return trim(core.sh(sprintf("head -c %d /dev/urandom | hexdump -v -e '1/1 \"%%02x\"'", bytes)));
}

function list() {
	let out = [{ id: 'owner', name: 'Owner', role: 'owner' }];
	core.cursor().foreach('doorman', 'user', (s) => {
		push(out, { id: s['.name'], name: s.name ?? '', role: s.role ?? 'viewer', created: +(s.created ?? 0) });
	});
	return out;
}

// Who sent this request (from its Bearer token), or null.
function from_token(token) {
	if (!length(token ?? '')) return null;
	let c = core.cursor();
	if (token === c.get('doorman', 'main', 'token')) return { id: 'owner', name: 'Owner', role: 'owner' };
	let who = null;
	c.foreach('doorman', 'user', (s) => {
		if (!who && length(s.token ?? '') && s.token === token)
			who = { id: s['.name'], name: s.name ?? '', role: s.role ?? 'viewer' };
	});
	return who;
}

// A person by their id ('owner' or a user section), or null if removed.
function by_id(id) {
	if (id == 'owner') return { id: 'owner', name: 'Owner', role: 'owner' };
	let c = core.cursor();
	if (!match('' + id, /^u_[0-9a-f]+$/) || c.get('doorman', id) != 'user') return null;
	return { id, name: c.get('doorman', id, 'name') ?? '', role: c.get('doorman', id, 'role') ?? 'viewer' };
}

function router_name() {
	return trim(core.sh('uci -q get system.@system[0].hostname')) || 'Router';
}

function pair_url(token) {
	let ip = trim(core.sh('tailscale ip -4 2>/dev/null | head -1')) || core.cursor().get('network', 'lan', 'ipaddr');
	let enc = (s) => replace(s, /[^A-Za-z0-9._~-]/g, (ch) => sprintf('%%%02X', ord(ch)));
	return sprintf('doorman://pair?u=%s&t=%s&n=%s', enc('http://' + ip + ':8099'), token, enc(router_name()));
}

function add(name, role) {
	name = trim('' + (name ?? ''));
	if (!length(name) || length(name) > 40) return { error: 'give a name (up to 40 characters)' };
	if (!(role in ROLES)) return { error: 'role must be admin or viewer' };
	let c = core.cursor();
	let id = 'u_' + rand_hex(4);
	let token = rand_hex(24);
	c.set('doorman', id, 'user');
	c.set('doorman', id, 'name', name);
	c.set('doorman', id, 'role', role);
	c.set('doorman', id, 'token', token);
	c.set('doorman', id, 'created', '' + core.now());
	c.commit('doorman');
	return { ok: true, id, name, role, token, pair_url: pair_url(token) };
}

function del(id) {
	let c = core.cursor();
	if (c.get('doorman', id) != 'user') return { error: 'no such person' };
	let name = c.get('doorman', id, 'name');
	c.delete('doorman', id);
	c.commit('doorman');
	return { ok: true, name };
}

// What a role may do with an API action.
const OWNER_ONLY = ['users', 'user_add', 'user_del', 'uninstall', 'sites_set', 'pkg_updates_set', 'pkg_upload', 'remote_set'];

function allowed(who, action, method, q) {
	if (action in OWNER_ONLY) return who.role == 'owner';
	if (who.role == 'viewer') {
		if (method != 'GET') return false;
		if (q.reveal == '1') return false;          // WiFi passwords
		if (action == 'syslog') return false;       // who signed in, from where
		return true;
	}
	return true;
}

return { list, from_token, by_id, add, del, allowed, pair_url, router_name };
