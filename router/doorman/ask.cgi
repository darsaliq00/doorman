#!/usr/bin/ucode
// The page a paused device sees (see family.uc). Open to every device at
// home, so it does one thing only: let the asking device ask for more time.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let family = require('doorman.family');

let d = family.asker(getenv('REMOTE_ADDR') ?? '');
let error = '';
if (d?.paused_now && getenv('REQUEST_METHOD') == 'POST') {
	let n = min(+(getenv('CONTENT_LENGTH') ?? 0), 256);
	let m = match(n > 0 ? (fs.stdin.read(n) ?? '') : '', /(^|&)minutes=([0-9]{1,3})(&|$)/);
	let r = family.ask(d, m ? +m[2] : 0);
	if (r.error && r.error != 'asked already') error = 'Something went wrong. Please try again.';
}

let last = d ? family.asks()[d.mac] : null;
let recent = last && core.now() - last.time < 900;
let body;
if (!d?.paused_now) body = '<h1>You are online</h1><p>You can close this page.</p>';
else if (recent && last.state == 'waiting') body = '<h1>Asked</h1><p>Your request was sent. This page changes when there is an answer.</p>';
else if (recent && last.state == 'no') body = '<h1>Not now</h1><p>The answer was no. You can ask again later.</p>';
else if (!family.ask_on()) body = '<h1>Internet is paused</h1>';
else body = `<h1>Internet is paused</h1><p>You can ask for more time.</p>${error ? '<p class="err">' + error + '</p>' : ''}
<form method="post" action="/cgi-bin/ask"><button name="minutes" value="30">Ask for 30 minutes</button>
<button name="minutes" value="60">Ask for 1 hour</button></form>`;

print(`Status: 200 OK\r
Content-Type: text/html; charset=utf-8\r
Cache-Control: no-store\r
\r
<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
${recent && last.state == 'waiting' && d?.paused_now ? '<meta http-equiv="refresh" content="10;url=/cgi-bin/ask">' : ''}
<title>Internet is paused</title><style>
:root{color-scheme:light dark}
body{font:17px/1.5 system-ui,sans-serif;margin:0;min-height:100vh;display:grid;place-items:center;background:#f2f5fb;color:#141a24}
main{background:#fff;border-radius:20px;padding:28px;margin:16px;max-width:340px;width:calc(100% - 88px);box-sizing:content-box}
h1{font-size:24px;margin:0 0 8px}
button{font:inherit;width:100%;border-radius:14px;padding:14px;margin-top:12px;border:0;background:#1e6fd9;color:#fff;font-weight:600}
.err{color:#c62828}
@media(prefers-color-scheme:dark){body{background:#0e131b;color:#e6ebf4}main{background:#1a212c}.err{color:#ff8a80}}
</style></head><body><main>${body}</main></body></html>
`);
