// Doorman and a new Telegram bot: the app gives the bot's token, the owner
// opens the bot with a link and taps Start, and the router finds out by itself
// which chat is theirs. The link carries a random code that only the app
// showed, so somebody else who finds the bot can't become its owner.
//
// Also gives the bot Doorman's picture and a description. Making the bot
// itself is something only a person can do, with @BotFather.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const LINK = core.RUN + '/telegram.link';
const KEEP = 900, POLL = 8;
const PHOTO = '/usr/share/doorman/bot.jpg';
const SHORT = 'Alerts and buttons from my own router, by Doorman.';
const LONG = 'This bot belongs to one router and answers only its owner. It sends alerts, and with the menu turned on it shows who is online, tests the connection and more.\n\nMade with Doorman, a free app for OpenWrt routers.';

let bot = () => require('doorman.buttons'), push_ = () => require('doorman.push');

function pending() {
	let l = core.read_json(LINK, null);
	if (type(l) != 'object') return null;
	if (l.until > core.mono()) return l;
	fs.unlink(LINK);
	return null;
}

function save(l) {
	core.ensure_dir(core.RUN);
	fs.writefile(LINK, '');
	fs.chmod(LINK, 0600);
	core.write_json(LINK, l);
	fs.chmod(LINK, 0600);
}

// token: the token alone, or the whole message from @BotFather.
function begin(b) {
	let m = match('' + (b.token ?? ''), /([0-9]{5,15}:[A-Za-z0-9_-]{30,64})/);
	if (!m) return { error: 'no bot token in that text. It looks like 123456789:AAF… and comes from @BotFather' };
	let f = { service: 'telegram', token: m[1] }, me = bot().call(f, 'getMe', {}, 12);
	if (me.error) return { error: me.http === 0 || me.http >= 400 || me.stop ? 'Telegram does not know this token: copy it again from @BotFather' : me.error };
	let name = me.result?.username;
	if (!match('' + (name ?? ''), /^[A-Za-z0-9_]{3,64}$/s)) return { error: 'Telegram gave an odd answer' };
	let hook = bot().call(f, 'getWebhookInfo', {}, 12);
	if (hook.error) return { error: hook.error };
	if (length(hook.result?.url ?? '')) return { error: bot().SHARED };
	let l = { token: m[1], name, code: bot().nonce(), next: 0, until: core.mono() + KEEP, buttons: !!b.buttons, menu: !!b.menu };
	save(l);
	bot().stop();      // two that ask for one bot's messages get in each other's way
	return { ok: true, bot: name, link: sprintf('https://t.me/%s?start=%s', name, l.code) };
}

// Did they tap Start? The app asks again until it says done.
function check() {
	let l = pending();
	if (!l) return { error: 'this took too long: start again' };
	let f = { service: 'telegram', token: l.token };
	let r = bot().call(f, 'getUpdates', { offset: l.next, timeout: POLL, allowed_updates: ['message'] }, POLL + 10);
	if (r.error) return r.http == 409 ? { error: bot().SHARED } : r.stop && r.http !== 0 ? { error: r.error } : { waiting: true };
	let who = null;
	for (let u in type(r.result) == 'array' ? r.result : []) {
		if (type(u.update_id) != 'int') continue;
		l.next = u.update_id + 1;
		let x = u.message;
		if (type(x) == 'object' && x.chat?.type == 'private' && type(x.from?.id) == 'int' && x.from.id > 0 && x.chat.id === x.from.id && x.text === '/start ' + l.code) who = x.from;
	}
	// Cancelled or started over meanwhile.
	if (pending()?.code != l.code) return { error: 'this was cancelled' };
	if (!who) { save(l); return { waiting: true }; }
	let s = push_().set({ service: 'telegram', token: l.token, chat: '' + who.id, on: true, buttons: l.buttons, menu: l.menu });
	if (s.error) return s;
	bot().begin_at(l.token, l.next);
	fs.unlink(LINK);
	return { done: true, bot: l.name, name: require('doorman.menu').clean(who.first_name ?? '', 40) };
}

function cancel() { fs.unlink(LINK); return { ok: true }; }

// The picture and the words. A picture can only be sent as a file.
function look() {
	let f = push_().conf(core.cursor());
	if (f.service != 'telegram' || !length(f.token)) return { error: 'pick Telegram first' };
	let words = bot().call(f, 'setMyShortDescription', { short_description: SHORT }, 12);
	if (words.error) return { error: words.error };
	bot().call(f, 'setMyDescription', { description: LONG }, 12);
	let jpg = fs.readfile(PHOTO);
	if (!length(jpg ?? '')) return { ok: true, photo: false };
	let edge = 'doorman' + bot().nonce();
	let r = bot().call(f, 'setMyProfilePhoto', null, 40, { type: 'multipart/form-data; boundary=' + edge,
		data: sprintf('--%s\r\nContent-Disposition: form-data; name="photo"\r\n\r\n{"type":"static","photo":"attach://pic"}\r\n--%s\r\nContent-Disposition: form-data; name="pic"; filename="doorman.jpg"\r\nContent-Type: image/jpeg\r\n\r\n', edge, edge) +
			jpg + '\r\n--' + edge + '--\r\n' });
	return r.error ? { ok: true, photo: false, why: r.error } : { ok: true, photo: true };
}

return { pending, begin, check, cancel, look };
