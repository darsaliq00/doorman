#!/usr/bin/ucode
// Doorman guest login page (see portal.uc). Open to anyone on the guest
// WiFi, so it does one thing only: let the asking device in.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let portal = require('doorman.portal');

function esc(s) {
	return replace(replace(replace(replace('' + s, /&/g, '&amp;'), /</g, '&lt;'), />/g, '&gt;'), /"/g, '&quot;');
}
function unesc(s) {
	return replace(replace(s ?? '', /\+/g, ' '), /%([0-9A-Fa-f]{2})/g, (m, h) => chr(hex(h)));
}

let f = portal.conf(core.cursor()), mac = portal.mac_of(getenv('REMOTE_ADDR') ?? '');
let error = '', online = mac && portal.allowed()[mac] != null;

if (getenv('REQUEST_METHOD') == 'POST' && f.on && !online) {
	let n = min(+(getenv('CONTENT_LENGTH') ?? 0), 2048), code = '';
	for (let kv in split(n > 0 ? (fs.stdin.read(n) ?? '') : '', '&'))
		if (substr(kv, 0, 5) == 'code=') code = trim(unesc(substr(kv, 5)));
	if (!mac) error = 'Join the guest WiFi first.';
	else if (length(f.code) && code != f.code) { system('sleep 2'); error = 'That code is not right.'; }
	else if (portal.let_in(mac, f.hours)) online = true;
	else error = 'Something went wrong. Please try again.';
}

let body = online
	? '<p class="ok">You are online.</p><p>You can close this page.</p>'
	: `<p>${esc(f.message)}</p>${error ? '<p class="err">' + esc(error) + '</p>' : ''}
<form method="post" action="/cgi-bin/portal">
${length(f.code) ? '<input name="code" placeholder="Code" autocomplete="off" autocapitalize="none" required>' : ''}
<button>Connect</button></form>`;

print(`Status: 200 OK\r
Content-Type: text/html; charset=utf-8\r
Cache-Control: no-store\r
\r
<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(f.title)}</title><style>
:root{color-scheme:light dark}
body{font:17px/1.5 system-ui,sans-serif;margin:0;min-height:100vh;display:grid;place-items:center;background:#f2f5fb;color:#141a24}
main{background:#fff;border-radius:20px;padding:28px;margin:16px;max-width:340px;width:calc(100% - 88px);box-sizing:content-box}
h1{font-size:24px;margin:0 0 8px}
input,button{font:inherit;width:100%;box-sizing:border-box;border-radius:14px;padding:14px;margin-top:12px}
input{border:1px solid #b7c2d4;background:transparent;color:inherit}
button{border:0;background:#1e6fd9;color:#fff;font-weight:600}
.err{color:#c62828}.ok{color:#2e7d32;font-weight:600}
@media(prefers-color-scheme:dark){body{background:#0e131b;color:#e6ebf4}main{background:#1a212c}.err{color:#ff8a80}.ok{color:#7bd389}}
</style></head><body><main><h1>${esc(f.title)}</h1>${body}</main></body></html>
`);
