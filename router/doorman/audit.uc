// Doorman activity log: who changed what and when, with undo.
//
// Every change made through the app is written to /etc/doorman/audit.jsonl
// (kept across reboots). For setting changes, the settings files as they were
// before are kept too (last 10), so the change can be undone. Undo is only
// offered while nothing else has changed those files since, so it never
// throws away a later change.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = '/etc/doorman';
const LOG = DIR + '/audit.jsonl';
const UNDO = DIR + '/undo';
const KEEP_UNDO = 10;

const DOORMAN = [['doorman'], ['/usr/bin/doorman apply']];
const WIFI = [['wireless'], ['wifi reload']];
const GUEST = [['network', 'dhcp', 'firewall', 'wireless', 'doorman'],
	['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', 'wifi reload']];

// Actions whose settings can be put back: [config files, reload commands].
const UNDOABLE = {
	approve: DOORMAN, unapprove: DOORMAN, block: DOORMAN, forget: DOORMAN, rename: DOORMAN,
	mac_add: DOORMAN, mac_bulk: DOORMAN, wifi_block: DOORMAN,
	device_set: DOORMAN, enforce: DOORMAN,
	device_move: [['doorman', 'dhcp'], ['/usr/bin/doorman apply', '/etc/init.d/dnsmasq reload']],
	family_add: DOORMAN, family_set: DOORMAN, family_del: DOORMAN, bonus: DOORMAN, ask_answer: DOORMAN,
	wifi_set: WIFI, radio_set: WIFI,
	wifi_adopt: [['wireless', 'doorman'], ['wifi reload']],
	guest_setup: GUEST, guest_enable: GUEST,
	lan_set: [['network', 'dhcp'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload']],
	fixed_add: [['dhcp'], ['/etc/init.d/dnsmasq reload']],
	fixed_del: [['dhcp'], ['/etc/init.d/dnsmasq reload']],
	offload_off: [['firewall'], ['/etc/init.d/firewall reload']],
	// With how long it stays open (openport.uc).
	forward_add: [['firewall', 'doorman'], ['/etc/init.d/firewall reload']],
	forward_set: [['firewall', 'doorman'], ['/etc/init.d/firewall reload']],
	forward_del: [['firewall', 'doorman'], ['/etc/init.d/firewall reload']],
	only_wifi: WIFI,
	cast_set: [['firewall', 'doorman'], ['/etc/init.d/firewall reload']],
	sqm_set: [['sqm'], ['/etc/init.d/sqm restart']],
	iface_edit: [['network', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload']],
	iface_add: [['network', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload']],
	iface_delete: [['network', 'firewall', 'dhcp'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', '/etc/init.d/dnsmasq reload']],
	device_edit: [['network'], ['/etc/init.d/network reload']],
	vlan_add: [['network', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload']],
	vlan_edit: [['network'], ['/etc/init.d/network reload']],
	vlan_delete: [['network'], ['/etc/init.d/network reload']],
	wifi_steer_set: [['wireless', 'doorman'], ['wifi reload']],
	dhcp_server: [['dhcp'], ['/etc/init.d/odhcpd reload', '/etc/init.d/dnsmasq reload']],
	network_access: [['firewall'], ['/etc/init.d/firewall reload']],
	uplink_set: [['network', 'wireless', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload']],
	failover_set: [['network', 'firewall', 'doorman', 'wireless'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload']],
	jack_set:   [['network', 'dhcp', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', '/usr/bin/doorman ports-apply']],
	switch_set: [['network', 'doorman'], ['/etc/init.d/network reload']],
	wan_set:    [['network'], ['/etc/init.d/network reload']],
	vpn_add: [['network', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', '/usr/bin/doorman apply']],
	vpn_set: [['network', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', '/usr/bin/doorman apply']],
	vpn_delete: [['network', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', '/usr/bin/doorman apply']],
	network_vpn: [['network', 'dhcp', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', '/usr/bin/doorman apply']],
	network_add: [['network', 'dhcp', 'firewall', 'wireless', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', 'wifi reload']],
	network_delete: [['network', 'dhcp', 'firewall', 'wireless', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', 'wifi reload']],
};

// Changes worth recording that can't be undone.
const LOG_ONLY = ['reboot', 'wifi_restart', 'led_set', 'lights', 'port_lights', 'luci_session',
	'room_teach', 'room_forget', 'firmware_upgrade', 'backup', 'restore', 'install', 'wake', 'user_add', 'user_set', 'user_del', 'speedtest', 'bloat_test',
	'terminal', 'relay_add', 'relay_del', 'presence_set', 'mode_set', 'uninstall', 'rgb_set', 'adguard_login', 'adguard_setup', 'iface_action', 'adguard_dns', 'adguard_set', 'adguard_filter', 'adguard_refresh', 'adguard_rule', 'adguard_web', 'pkg_install', 'pkg_remove', 'pkg_update', 'pkg_refresh', 'pkg_upload', 'usb_share', 'usb_tv',
	'page_open', 'smart_find', 'smart_turn', 'smart_timer', 'smart_rule_add', 'smart_rule_del', 'smart_forget', 'load_add', 'load_stop', 'load_del',
	'visits_clear', 'bill_set', 'night_channel_set', 'holiday_set', 'odd_set', 'dhcp_watch_set', 'service_act',
	'game_set', 'game_auto', 'game_gamers', 'wifi_scan', 'schedule_add', 'schedule_del', 'schedule_set',
	'wan_reconnect', 'jack_restart', 'dns_set', 'speeds_set', 'push_set', 'push_test', 'telegram_link', 'telegram_look', 'discord_link', 'discord_look', 'ask_set', 'outages_set', 'outages_clear', 'ports_scan', 'ddns_set', 'guest_rotate',
	'wifikeys_set', 'wifikey_add', 'wifikey_set', 'wifikey_del', 'sites_set', 'timeline_set', 'portal_set', 'portal_kick',
	'mesh_setup', 'mesh_remove', 'mesh_link', 'mesh_link_close', 'mesh_profile', 'mesh_node_add', 'mesh_node_del'];

function keep() { return core.small() ? 100 : 500; }

function md5(path) {
	return split(trim(core.sh('md5sum ' + core.shq(path) + ' 2>/dev/null')), ' ')[0] ?? '';
}

// Called before an action runs: remember the settings it may change.
function before(action) {
	let u = UNDOABLE[action];
	if (!u) return null;
	let files = {};
	for (let c in u[0]) files[c] = fs.readfile('/etc/config/' + c) ?? '';
	return files;
}

function device_name(mac, skip_name) {
	mac = lc(mac ?? '');
	if (!length(mac)) return 'a device';
	let c = core.cursor();
	let sid = 'm_' + replace(mac, /:/g, '');
	let n = c.get('doorman', sid, 'name');
	if (!skip_name && length(n ?? '')) return n;
	let lease = match(fs.readfile('/tmp/dhcp.leases') ?? '', regexp(' ' + mac + ' \\S+ (\\S+)'));
	return lease && lease[1] != '*' ? lease[1] : mac;
}

function on_off(v) { return v ? 'on' : 'off'; }

// A short, readable line for the log.
function describe(a, b, q, res) {
	let mac = b.mac ?? q.mac;
	switch (a) {
	case 'approve':     return 'approved ' + device_name(mac) + (b.hours ? sprintf(' for %d hours', b.hours) : '') + (b.only ? ', internet only' : '');
	case 'unapprove':   return 'put back to waiting: ' + device_name(mac);
	case 'block':       return 'blocked ' + device_name(mac);
	case 'forget':      return 'forgot ' + device_name(mac);
	case 'device_move': return sprintf('moved the settings of %s to its new MAC %s', device_name(b.to), lc(b.to ?? ''));
	case 'mac_add':     return sprintf('%s %s by MAC', b.state == 'blocked' ? 'blocked' : 'allowed', b.name || b.mac || '');
	case 'mac_bulk':    return sprintf('%s a list of MAC addresses', b.state == 'blocked' ? 'blocked' : 'allowed');
	case 'wifi_block':  return b.on ? 'turned on: blocked devices can\'t join the WiFi' : 'turned off blocking devices from the WiFi';
	case 'rename':      return sprintf('renamed %s to "%s"', device_name(mac, true), b.name ?? q.name ?? '');
	case 'device_set':
		if (b.paused === true) return 'paused ' + device_name(mac) + (b.minutes ? sprintf(' for %d minutes', +b.minutes) : '');
		if (b.paused === false) return 'resumed ' + device_name(mac);
		if ('schedule' in b) return (b.schedule ? 'set a schedule for ' : 'removed the schedule of ') + device_name(mac);
		if ('name' in b) return sprintf('renamed %s to "%s"', device_name(mac, true), b.name);
		if ('blocks' in b) return 'changed the blocked sites of ' + device_name(mac);
		if ('profile' in b) return sprintf('changed the family profile of %s', device_name(mac));
		if ('speed' in b) return (!b.speed ? 'removed the speed limit of ' : b.speed.on === false ? 'turned off the speed limit of ' : 'set a speed limit for ') + device_name(mac);
		if ('kind' in b) return sprintf('changed what kind of device %s is', device_name(mac));
		if ('only' in b) return sprintf(b.only ? 'set %s to internet only' : 'let %s reach the other devices', device_name(mac));
		if ('presence' in b) return sprintf('turned home or away alerts %s for %s', on_off(!!b.presence), device_name(mac));
		if ('vpn' in b) return sprintf(b.vpn ? 'sent %s through a VPN' : 'took %s off the VPN', device_name(mac));
		return 'changed ' + device_name(mac);
	case 'offload_off': return 'turned flow offloading off';
	case 'enforce':     return 'turned protection ' + on_off((q.on ?? ('' + b.on)) in ['1', 'true']);
	case 'wifi_set': {
		let what = [];
		if ('ssid' in b) push(what, sprintf('name "%s"', b.ssid));
		if ('key' in b) push(what, 'password');
		if ('disabled' in b) push(what, b.disabled ? 'turned off' : 'turned on');
		if ('hidden' in b) push(what, b.hidden ? 'hidden' : 'visible');
		return 'changed WiFi ' + (b.id ?? '') + (length(what) ? ': ' + join(', ', what) : '');
	}
	case 'radio_set':   return 'changed radio ' + (b.id ?? '') + ((b.channel != null) ? ' channel ' + b.channel : '') + (b.htmode ? ' width ' + b.htmode : '');
	case 'wifi_restart':return 'restarted WiFi';
	case 'wifi_adopt':  return sprintf('took over the WiFi of %s', length('' + (b.from ?? '')) ? b.from : 'the main router');
	case 'wifikeys_set': return sprintf('turned %s %s', b.net == 'guest' ? 'visitor cards' : 'WiFi passwords per person', on_off(!!b.on));
	case 'wifikey_set': return 'changed which WiFi a password works on';
	case 'wifikey_add': return b.net == 'guest' ? sprintf('made a visitor card for %d h%s', +(b.hours ?? 0), length(b.name ?? '') ? ' (' + b.name + ')' : '') : sprintf('gave %s their own WiFi password', b.name ?? '');
	case 'visits_clear': return 'cleared the list of earlier visitors';
	case 'bill_set':    return 'changed how the internet bill is shared';
	case 'wifikey_del': return res?.net == 'guest' ? 'removed a visitor card' : sprintf('took away the WiFi password of %s', res?.name ?? '');
	case 'guest_setup': return 'set up guest WiFi';
	case 'guest_enable':return 'turned guest WiFi ' + on_off(!!b.on);
	case 'lan_set':     return 'changed home network settings';
	case 'fixed_add':   return sprintf('gave %s a fixed address %s', b.name ?? b.mac ?? 'a device', b.ip ?? '');
	case 'fixed_del':   return 'removed a fixed address';
	case 'forward_add': return sprintf('added port forward %s to %s:%s', b.ext_port ?? '', b.ip ?? '', b.port || b.ext_port || '') + (b.hours ? sprintf(' for %d h', +b.hours) : '');
	case 'forward_set': return b.hours ? sprintf('opened a port forward for %d h', +b.hours) : 'hours' in b ? 'opened a port forward' : ('enabled' in b) ? 'turned a port forward ' + on_off(!!b.enabled)
		: sprintf('changed port forward %s to %s:%s', b.ext_port ?? '', b.ip ?? '', b.port || b.ext_port || '');
	case 'forward_del': return 'removed a port forward';
	case 'sqm_set':
		if (b.enabled === false) return 'turned SQM off';
		return 'set SQM' + (b.download ? sprintf(' down %d', b.download) : '') + (b.upload ? sprintf(' up %d', b.upload) : '') + ' kbit/s';
	case 'reboot':      return 'restarted the router';
	case 'led_set':     return 'changed light ' + (b.name ?? '');
	case 'lights':      return 'turned lights ' + on_off(!!b.on);
	case 'port_lights': return 'turned port lights ' + on_off(!!b.on);
	case 'luci_session':return 'opened router settings (LuCI)';
	case 'firmware_upgrade': return 'started a firmware upgrade';
	case 'backup':      return 'saved a settings backup';
	case 'restore':     return 'restored a settings backup';
	case 'install':     return 'installed ' + (b.package ?? 'a package');
	case 'room_teach':  return sprintf('taught the room radar "%s"', b.name ?? '');
	case 'room_forget': return sprintf('removed "%s" from the room radar', b.name ?? '');
	case 'wake':        return 'woke ' + device_name(mac);
	case 'user_add':    return sprintf('invited %s (%s)', res?.name ?? b.name ?? '', res?.role ?? b.role ?? '');
	case 'user_set':    return sprintf('changed what %s may do (%s)', res?.name ?? '', res?.role ?? '');
	case 'user_del':    return 'removed ' + (res?.name ?? 'a person');
	case 'speedtest':   return 'ran a speed test';
	case 'bloat_test':  return 'ran a lag test (' + (res?.grade ?? '?') + ')';
	case 'terminal':    return 'opened a terminal';
	case 'relay_add':   return sprintf('let %s be reached through this router\'s Tailscale', res?.name ?? b.ip ?? '');
	case 'relay_del':   return sprintf('stopped reaching %s through this router\'s Tailscale', res?.name ?? '');
	case 'presence_set': return sprintf('set the time until a device counts as gone to %d min', res?.minutes ?? 0);
	case 'rgb_set':     return b.color == 'status' ? 'set the light to show the internet status' : b.color == 'auto' ? 'set the light colour to automatic'
		: sprintf('set the light colour to %s%s', b.color ?? '?', b.blink ? ' (blinking)' : '');
	case 'adguard_login': return 'connected AdGuard Home';
	case 'iface_action': return sprintf('%s interface %s', b.action == 'down' ? 'stopped' : b.action == 'up' ? 'started' : 'restarted', b.name ?? '');
	case 'iface_edit': return sprintf('changed interface %s', b.name ?? '');
	case 'iface_add': return sprintf('added interface %s', b.name ?? '');
	case 'iface_delete': return sprintf('deleted interface %s', b.name ?? '');
	case 'device_edit': return sprintf('changed network device %s', b.name ?? '');
	case 'vlan_add': return sprintf('added VLAN %s', '' + (b.set?.vid ?? ''));
	case 'vlan_edit': return 'changed the ports of a VLAN';
	case 'vlan_delete': return 'deleted a VLAN';
	case 'wan_set':     return sprintf('changed the internet connection to %s', { dhcp: 'automatic (DHCP)', pppoe: 'PPPoE', static: 'a fixed address' }[b.set?.proto] ?? '?');
	case 'mesh_setup':  return 'turned the mesh on';
	case 'mesh_remove': return 'turned the mesh off';
	case 'mesh_link':   return 'started preparing a new mesh router';
	case 'mesh_link_close': return 'finished with the cable to the new mesh router';
	case 'mesh_profile': return 'copied the WiFi settings to a mesh router';
	case 'mesh_node_add': return sprintf('added mesh router %s', b.name ?? '');
	case 'mesh_node_del': return 'removed a mesh router from the list';
	case 'family_add':  return sprintf('added the family profile "%s"', b.name ?? '');
	case 'family_del':  return sprintf('removed the family profile "%s"', res?.name ?? '');
	case 'family_set': {
		let n = b.set?.name ?? core.cursor().get('doorman', b.id ?? '', 'name') ?? '', f = b.set ?? {};
		if ('paused' in f) return (f.paused ? 'paused ' : 'resumed ') + 'family profile ' + n + (f.paused && f.minutes ? ' for ' + int(f.minutes) + ' minutes' : '');
		if ('schedule' in f) return (f.schedule ? 'set a schedule for ' : 'removed the schedule of ') + 'family profile ' + n;
		if ('blocks' in f) return 'changed the blocked sites of family profile ' + n;
		if ('time' in f) return 'changed the time limits of family profile ' + n;
		if ('homework' in f) return !('minutes' in (f.homework ?? {})) ? sprintf('%s YouTube during homework for %s', f.homework?.youtube ? 'allowed' : 'blocked', n)
			: +(f.homework.minutes ?? 0) > 0 ? sprintf('turned homework mode on for %s, %d min', n, +f.homework.minutes) : 'ended homework mode for ' + n;
		if ('safe' in f) return sprintf('turned safe search for %s %s', n, on_off(!!f.safe));
		if ('adult' in f) return sprintf('turned the adult site filter for %s %s', n, on_off(!!f.adult));
		if ('watch' in f) return sprintf('turned the alerts for %s %s', n, on_off(!!f.watch?.on));
		return 'changed family profile ' + n;
	}
	case 'bonus': {
		let n = b.id ? (core.cursor().get('doorman', b.id, 'name') ?? '') : device_name(mac);
		return +(b.minutes ?? 0) > 0 ? sprintf('gave %s %d more minutes', n, +b.minutes) : 'ended the extra time of ' + n;
	}
	case 'ask_answer':  return sprintf(b.ok ? 'allowed %s more time' : 'refused %s more time', device_name(mac));
	case 'ask_set':     return 'turned asking for more time ' + on_off(!!b.on);
	case 'outages_set': return 'turned the outage log ' + on_off(!!b.on);
	case 'outages_clear': return 'cleared the outage log';
	case 'ports_scan':  return 'checked the devices for open ports';
	case 'ddns_set':    return b.set?.on ? sprintf('set up dynamic DNS for %s', b.set?.host ?? '') : 'turned dynamic DNS off';
	case 'guest_rotate': return b.now ? 'gave guest WiFi a new password'
		: b.every ? sprintf('set a new guest password every %s', b.every) : 'turned the automatic guest password off';
	case 'timeline_set': return sprintf('turned the timeline of %s %s', b.id ? (core.cursor().get('doorman', b.id, 'name') ?? '') : device_name(mac), on_off(!!b.on));
	case 'night_channel_set': return 'turned the quieter channel at night ' + on_off(!!b.on);
	case 'holiday_set': return b.on ? 'turned holiday mode on' : 'turned holiday mode off';
	case 'odd_set':     return 'on' in b ? 'turned the watch over odd uploads ' + on_off(!!b.on) : 'picked the devices to watch for odd uploads';
	case 'dhcp_watch_set': return 'on' in b ? 'turned the watch for a second router ' + on_off(!!b.on) : sprintf(b.ok ? '%s may hand out addresses' : '%s may no longer hand out addresses', device_name(b.mac));
	case 'service_act': return sprintf('%s %s', { start: 'started', stop: 'stopped', restart: 'restarted', enable: 'turned on at the start:', disable: 'turned off at the start:' }[b.action] ?? 'changed', b.id ?? '');
	case 'sites_set':   return 'turned top sites ' + on_off(!!b.on);
	case 'failover_set': return 'turned backup internet ' + on_off(!!b.set?.on);
	case 'portal_set':  return 'turned the guest login page ' + on_off(!!b.set?.on);
	case 'portal_kick': return 'logged a guest out';
	case 'vpn_add':     return sprintf('added VPN %s', b.set?.name ?? '');
	case 'vpn_set':     return ('on' in (b.set ?? {})) ? 'turned a VPN ' + on_off(!!b.set.on)
		: ('kill_switch' in (b.set ?? {})) ? 'turned a VPN\'s kill switch ' + on_off(!!b.set.kill_switch) : 'renamed a VPN';
	case 'vpn_delete':  return 'removed a VPN';
	case 'uplink_set':  return b.on ? sprintf('connected the router to WiFi network %s for internet', b.set?.ssid ?? '') : 'turned off internet over WiFi';
	case 'network_access': return sprintf('changed what network %s can reach', b.name ?? '');
	case 'network_vpn': return sprintf(b.vpn ? 'sent all of network %s through a VPN' : 'took network %s off the VPN', b.name ?? '');
	case 'only_wifi': return 'had the WiFi send everything through the firewall';
	case 'cast_set': return length(b.networks ?? []) ? 'turned casting on for ' + join(', ', b.networks) : 'turned casting between networks off';
	case 'network_add': return sprintf('added network %s', b.set?.name ?? '');
	case 'network_delete': return sprintf('removed network %s', b.name ?? '');
	case 'dhcp_server': return 'turned the DHCP server ' + (b.on ? 'on' : 'off');
	case 'uninstall':   return b.purge ? 'removed Doorman from the router, with its settings' : 'removed Doorman from the router';
	case 'mode_set':    return b.mode == 'ap' ? 'switched to access point mode' : 'switched back to router mode';
	case 'wifi_steer_set': return b.on ? 'gave 2.4 and 5 GHz one WiFi name' : 'gave 2.4 and 5 GHz their own WiFi names again';
	case 'adguard_setup': return 'set up AdGuard Home';
	case 'adguard_dns': return b.on ? 'sent DNS through AdGuard Home' : 'stopped sending DNS through AdGuard Home';
	case 'adguard_set':
		if (b.enabled) return 'turned ad blocking on';
		return +(b.minutes ?? 0) > 0 ? sprintf('paused ad blocking for %d min', +b.minutes) : 'turned ad blocking off';
	case 'adguard_filter': return sprintf('turned block list %s %s', b.url ?? '', on_off(!!b.enabled));
	case 'adguard_refresh': return 'updated the ad block lists';
	case 'adguard_rule': return sprintf('%s %s in AdGuard Home', b.action == 'block' ? 'blocked' : b.action == 'allow' ? 'allowed' : 'cleared the rule for', b.domain ?? '');
	case 'adguard_web': return 'opened AdGuard Home';
	case 'pkg_install': return 'installed package ' + (b.name ?? '');
	case 'pkg_remove':  return 'removed package ' + (b.name ?? '');
	case 'pkg_update':  return 'updated package ' + (b.name ?? '');
	case 'pkg_refresh': return 'refreshed the package list';
	case 'page_open':   return sprintf('opened the page of %s (port %s) from away', res?.name ?? device_name(mac), b.port ?? '');
	case 'smart_find':  return 'looked for smart plugs and lights';
	case 'smart_turn':  return sprintf('turned %s %s', res?.name ?? device_name(mac), on_off(b.on)) + (b.on && b.level ? sprintf(' at %d%%', +b.level) : '');
	case 'smart_timer': return +(b.minutes ?? 0) ? sprintf('set %s to turn %s in %d minutes', device_name(mac), on_off(b.on), +b.minutes) : 'ended the timer of ' + device_name(mac);
	case 'smart_rule_add': return sprintf('set %s to turn %s at %s', device_name(mac), on_off(b.on), b.time ?? '');
	case 'smart_rule_del': return 'removed a set time of a plug or light';
	case 'smart_forget': return 'took a plug or light off the list: ' + device_name(mac);
	case 'load_add':    return sprintf('started the download "%s" to the USB drive', res?.name ?? '');
	case 'load_stop':   return sprintf('stopped the download "%s"', res?.name ?? '');
	case 'load_del':    return sprintf('took the download "%s" off the list', res?.name ?? '');
	case 'usb_share':   return sprintf('turned file sharing %s for %s', b.on ? 'on' : 'off', b.path ?? '');
	case 'usb_tv':      return sprintf('turned media for TVs %s for %s', b.on ? 'on' : 'off', b.path ?? '');
	case 'pkg_upload':  return sprintf('installed Doorman from the file %s', b.name ?? '');
	case 'game_set':    return 'turned game mode ' + (b.on ? 'on' : 'off');
	case 'game_auto':   return 'turned automatic game mode ' + (b.on ? 'on' : 'off');
	case 'game_gamers': return 'changed the game mode devices';
	case 'wifi_scan':   return 'scanned for nearby WiFi';
	case 'schedule_add': return 'added a schedule: ' + (b.action ?? '') + ' at ' + (b.time ?? '') + (b.date ? ', once on ' + b.date : '');
	case 'wan_reconnect': return 'reconnected the internet';
	case 'jack_restart': return sprintf('restarted the link of port %s', b.id ?? '');
	case 'jack_set': {
		let f = b.set ?? {}, n = b.id ?? '';
		if ('on' in f) return sprintf('turned port %s %s', n, on_off(!!f.on));
		if ('job' in f) return sprintf('moved port %s to the network %s', n, f.job == 'lan' ? 'home' : f.job);
		if ('vlan' in f) return sprintf('put port %s in VLAN %s', n, '' + f.vlan);
		if ('limit' in f) return (f.limit?.down || f.limit?.up) ? sprintf('set a speed limit for port %s', n) : sprintf('removed the speed limit of port %s', n);
		return sprintf('renamed port %s to "%s"', n, f.name ?? '');
	}
	case 'switch_set': {
		let f = b.set ?? {};
		if ('uplink' in f) return f.uplink ? sprintf('set port %s as the one to the main router', f.uplink) : 'let the switch find the port to the main router';
		if ('loop' in f) return 'turned loop detection ' + on_off(!!f.loop);
		if ('igmp' in f) return 'turned IGMP snooping ' + on_off(!!f.igmp);
		if ('mirror' in f) return f.mirror ? sprintf('copied the traffic of port %s to port %s', f.mirror.from, f.mirror.to) : 'stopped copying a port';
		return 'changed the joined ports';
	}
	case 'dns_set': {
		let f = b.set ?? {};
		return f.provider == 'auto' ? 'set DNS back to automatic' : sprintf('set DNS to %s%s', f.provider ?? '?', f.encrypted ? ', encrypted' : '');
	}
	case 'speeds_set': return b.set?.clear ? 'cleared the speed test history' : 'turned the nightly speed test ' + on_off(!!b.set?.on);
	case 'push_test':   return 'sent a test alert from the router';
	case 'push_set':
		if ('service' in (b.set ?? {})) return 'changed where the router sends its alerts';
		if ('events' in (b.set ?? {})) return 'changed which alerts the router sends';
		if ('menu' in (b.set ?? {})) return 'turned the menu of the bot ' + on_off(!!b.set.menu);
		if ('big' in (b.set ?? {})) return 'turned restarting from the bot ' + on_off(!!b.set.big);
		if ('buttons' in (b.set ?? {})) return 'turned the buttons of the bot ' + on_off(!!b.set.buttons);
		return 'turned alerts sent by the router ' + on_off(!!b.set?.on);
	case 'telegram_link': return 'connected the Telegram bot ' + (res?.bot ?? '');
	case 'telegram_look': return 'gave the Telegram bot its picture and texts';
	case 'discord_link': return 'connected the Discord bot ' + (res?.bot ?? '');
	case 'discord_look': return 'gave the Discord bot its picture and text';
	case 'schedule_del': return 'removed a schedule';
	case 'schedule_set': return (b.enabled ? 'turned on' : 'turned off') + ' a schedule';
	}
	return a;
}

function load() {
	let out = [];
	for (let line in split(fs.readfile(LOG) ?? '', '\n')) {
		if (!length(line)) continue;
		try { push(out, json(line)); } catch (e) {}
	}
	return out;
}

function prune_undo(entries) {
	// Keep settings copies only for the newest KEEP_UNDO undoable entries.
	let keepids = {};
	let n = 0;
	for (let i = length(entries) - 1; i >= 0 && n < KEEP_UNDO; i--)
		if (entries[i].undo) { keepids['' + entries[i].id] = true; n++; }
	for (let d in fs.glob(UNDO + '/*')) {
		let id = fs.basename(d);
		if (!keepids[id]) system('rm -rf ' + core.shq(d));
	}
}

// Called after an action ran without error.
function record(who, a, b, q, res, saved) {
	if (!(a in LOG_ONLY) && !UNDOABLE[a]) return;
	// The app asks again and again whether it worked: only when it did.
	if (a in ['telegram_link', 'discord_link'] && !res?.done) return;
	core.ensure_dir(DIR);
	let entries = load();
	let id = length(entries) ? (entries[length(entries) - 1].id ?? 0) + 1 : 1;
	let e = { id, time: core.now(), who: who.name, role: who.role, action: a, text: describe(a, b ?? {}, q ?? {}, res), needs: require('doorman.users').needs(a, b ?? {}) };

	if (saved) {
		let changed = {}, any = false;
		for (let c, before_txt in saved) {
			let now_txt = fs.readfile('/etc/config/' + c) ?? '';
			if (now_txt !== before_txt) { changed[c] = before_txt; any = true; }
		}
		if (any) {
			let d = UNDO + '/' + id;
			system('mkdir -p ' + core.shq(d));
			let after = {};
			for (let c, txt in changed) {
				fs.writefile(d + '/' + c, txt);
				after[c] = md5('/etc/config/' + c);
			}
			e.undo = { configs: keys(changed), after };
		}
	}
	push(entries, e);
	if (length(entries) > keep()) entries = slice(entries, -keep());
	let tmp = LOG + '.tmp';
	fs.writefile(tmp, join('\n', map(entries, (x) => sprintf('%J', x))) + '\n');
	fs.rename(tmp, LOG);
	if (e.undo) prune_undo(entries);
}

// Can this entry still be undone? Only if its settings files are exactly as
// the change left them.
function can_undo(e) {
	if (!e.undo || e.undone) return false;
	if (!fs.stat(UNDO + '/' + e.id)) return false;
	for (let c, sum in e.undo.after)
		if (md5('/etc/config/' + c) != sum) return false;
	return true;
}

// Undoing a change needs the same permissions as making it.
function may_undo(e, who) {
	let users = require('doorman.users');
	for (let p in (e.needs ?? users.needs(e.action, null))) if (!users.has(who, p)) return false;
	return true;
}

function list(n, who) {
	let entries = load();
	n = min(max(int(n ?? 100), 1), 500);
	let out = [];
	for (let i = length(entries) - 1; i >= 0 && length(out) < n; i--) {
		let e = entries[i];
		push(out, { id: e.id, time: e.time, who: e.who, role: e.role, action: e.action, text: e.text,
			undone: !!e.undone, can_undo: (!who || may_undo(e, who)) && can_undo(e) });
	}
	return { entries: out };
}

function undo(id, who) {
	let entries = load();
	let e = null;
	for (let x in entries) if (x.id == +id) e = x;
	if (!e) return { error: 'no such entry' };
	if (!may_undo(e, who)) return { error: 'you may not make this change, so you can\'t undo it' };
	if (!can_undo(e)) return { error: 'this change can\'t be undone any more (something changed since)' };
	let a = UNDOABLE[e.action];
	let files = {};
	for (let c in e.undo.configs) files[c] = fs.readfile(UNDO + '/' + e.id + '/' + c) ?? '';
	let services = a[1];
	let res = core.apply_files(files, services, 90);
	if (res?.error) return res;

	// Mark it undone and log the undo itself.
	e.undone = true;
	let tmp = LOG + '.tmp';
	fs.writefile(tmp, join('\n', map(entries, (x) => sprintf('%J', x))) + '\n');
	fs.rename(tmp, LOG);
	system('rm -rf ' + core.shq(UNDO + '/' + e.id));
	let entries2 = load();
	push(entries2, { id: length(entries2) ? (entries2[length(entries2) - 1].id ?? 0) + 1 : 1, time: core.now(), who: who.name, role: who.role, action: 'undo', text: 'undid: ' + e.text });
	fs.writefile(tmp, join('\n', map(entries2, (x) => sprintf('%J', x))) + '\n');
	fs.rename(tmp, LOG);
	return res;
}

return { before, record, list, undo, describe };
