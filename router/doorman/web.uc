// Doorman in the browser: signing in and the session cookie.
//
// The web app at http://doorman.lan/doorman/ calls the same API as the phone
// app, at /cgi-bin/doorman on the router's main web server. The phone app
// sends its key in an Authorization header; a browser signs in once and then
// sends a cookie instead, so the key is never kept where page scripts can
// read it.
//
// Two ways in:
//   router password  the root password, checked by rpcd like LuCI does.
//                    Signs in as the owner.
//   Doorman key      a person's key (or the pair link that carries it).
//                    Signs in as that person, with their role.
//
// Sessions are files in /tmp (gone after a restart, like LuCI's), each
// holding who signed in and when it ends. Who a session belongs to is looked
// up again on every request, so removing a person also ends their sessions.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let users = require('doorman.users');

const DIR = '/tmp/doorman/web';
const FAILS = '/tmp/doorman/web-fails.json';
const TTL = 7 * 86400;
const MAX_FAILS = 5;
const LOCK = 300;

function rand_hex(bytes) {
	return trim(core.sh(sprintf("head -c %d /dev/urandom | hexdump -v -e '1/1 \"%%02x\"'", bytes)));
}

function session_id() {
	let m = match(getenv('HTTP_COOKIE') ?? '', /(^|;)[ ]*dm_s=([0-9a-f]{64})([ ]*;|[ ]*$)/);
	return m ? m[2] : null;
}

function session_path(sid) { return DIR + '/' + sid; }

// Who this browser is signed in as, or null.
function from_cookie() {
	let sid = session_id();
	if (!sid) return null;
	let s = core.read_json(session_path(sid), null);
	if (!s || +s.exp < core.now()) {
		if (s) fs.unlink(session_path(sid));
		return null;
	}
	return users.by_id(s.user);
}

// A browser request that changes something must come from a page on this
// router. Two checks, either of which stops another site's page:
//  - the body must be JSON: a page on another site can only send that after
//    asking the router first (a CORS preflight), and the router never says yes;
//  - when the browser says where the request comes from (Origin), it must be
//    this same address.
// (uhttpd passes only a fixed set of headers to CGI scripts, so a custom
// header like X-Doorman can't be used for this.)
function same_origin() {
	if (!match(getenv('CONTENT_TYPE') ?? '', /^application\/json/)) return false;
	let origin = getenv('HTTP_ORIGIN');
	if (origin == null || origin == '') return true;
	let host = getenv('HTTP_HOST') ?? '';
	return length(host) > 0 && (origin == 'http://' + host || origin == 'https://' + host);
}

// Seconds left before another try is allowed, or 0.
function locked() {
	let f = core.read_json(FAILS, null);
	if (!f || +f.n < MAX_FAILS) return 0;
	let left = LOCK - (core.now() - +f.t);
	return left > 0 ? left : 0;
}

function note_failure() {
	let f = core.read_json(FAILS, null);
	if (!f || core.now() - +f.t >= LOCK) f = { n: 0, t: 0 };
	f.n = +f.n + 1;
	f.t = core.now();
	core.ensure_dir('/tmp/doorman');
	core.write_json(FAILS, f);
}

// The root password, checked by rpcd (the same check as LuCI's login).
function password_ok(pass) {
	let args = { username: 'root', password: pass, timeout: 30 };
	let ubus = null;
	try { ubus = require('ubus'); } catch (e) { ubus = null; }
	if (ubus) {
		let conn = ubus.connect();
		if (conn) {
			let r = conn.call('session', 'login', args);
			let sid = r?.ubus_rpc_session;
			if (sid) conn.call('session', 'destroy', { ubus_rpc_session: sid });
			conn.disconnect();
			return !!sid;
		}
	}
	let r = core.parse_json(core.sh('ubus call session login ' + core.shq(sprintf('%J', args))), null);
	let sid = r?.ubus_rpc_session;
	if (sid && match(sid, /^[0-9a-f]+$/s))
		core.sh('ubus call session destroy ' + core.shq(sprintf('%J', { ubus_rpc_session: sid })));
	return !!sid;
}

// A key as typed or pasted: the key itself, or a doorman://pair link.
function key_from(text) {
	text = trim('' + (text ?? ''));
	let m = match(text, /[?&]t=([0-9a-fA-F]+)/);
	return lc(m ? m[1] : text);
}

function prune() {
	let now = core.now();
	for (let f in (fs.lsdir(DIR) ?? [])) {
		let s = core.read_json(session_path(f), null);
		if (!s || +s.exp < now) fs.unlink(session_path(f));
	}
}

// body: { password } or { key }. Returns { who, sid, max_age } or { error }.
function login(body) {
	let wait = locked();
	if (wait) return { error: sprintf('Too many tries. Try again in %d minutes.', int((wait + 59) / 60)), wait, status: 429 };

	let who = null;
	if (body.password != null) {
		let p = '' + body.password;
		if (length(p) > 0 && length(p) <= 256 && password_ok(p))
			who = users.by_id('owner');
	} else if (body.key != null) {
		who = users.from_token(key_from(body.key));
	}
	if (!who) {
		note_failure();
		return { error: body.password != null ? 'That password is not right.' : 'That key is not valid on this router.', status: 401 };
	}

	fs.unlink(FAILS);
	core.ensure_dir(DIR);
	fs.chmod(DIR, 448);  // 0700
	prune();
	let sid = rand_hex(32);
	core.write_json(session_path(sid), { user: who.id, exp: core.now() + TTL, via: body.password != null ? 'password' : 'key' });
	return { who, sid, max_age: TTL };
}

function logout() {
	let sid = session_id();
	if (sid) fs.unlink(session_path(sid));
	return { ok: true };
}

function cookie(sid, max_age) {
	return sprintf('dm_s=%s; Path=/; Max-Age=%d; HttpOnly; SameSite=Strict', sid, max_age);
}

return { from_cookie, same_origin, login, logout, cookie };
