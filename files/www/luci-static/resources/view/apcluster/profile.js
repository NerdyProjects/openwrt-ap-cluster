'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';

const callStatus = rpc.declare({ object: 'apcluster', method: 'status' });
const callSetPassword = rpc.declare({ object: 'apcluster', method: 'set_password', params: [ 'password' ] });
const callTimezones = rpc.declare({ object: 'luci', method: 'getTimezones', expect: { '': {} } });
const KEY = /^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com) [A-Za-z0-9+/]+=*( [ -~]*)?$/;

// Asks for the new password twice; the access point turns it into a hash for the profile.
function password_dialog() {
	const a = E('input', { 'type': 'password', 'class': 'cbi-input-password', 'autocomplete': 'new-password' });
	const b = E('input', { 'type': 'password', 'class': 'cbi-input-password', 'autocomplete': 'new-password' });
	const set = () => {
		if (a.value.length < 8)
			return ui.addNotification(null, E('p', _('The password needs at least 8 characters.')), 'warning');
		if (a.value != b.value)
			return ui.addNotification(null, E('p', _('The two passwords differ.')), 'warning');
		return callSetPassword(a.value).then(r => {
			ui.hideModal();
			if (r?.error)
				return ui.addNotification(null, E('p', r.error), 'warning');
			ui.addNotification(null, E('p', _('The password is set here and goes to all access points with the profile.')), 'info');
			window.setTimeout(() => location.reload(), 1500);
		});
	};
	ui.showModal(_('Root password for all access points'), [
		E('p', {}, _('For SSH and LuCI on every access point. Only its hash goes into the profile.')),
		E('p', {}, [ E('label', {}, [ _('New password'), E('br'), a ]) ]),
		E('p', {}, [ E('label', {}, [ _('Again'), E('br'), b ]) ]),
		E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
			E('button', { 'class': 'btn cbi-button-positive', 'click': ui.createHandlerFn(null, set) }, _('Set'))
		])
	]);
}
const BANDS = [ [ '2g', '2.4 GHz' ], [ '5g', '5 GHz' ], [ '6g', '6 GHz' ] ];

function named_section(m, type, title, desc) {
	const s = m.section(form.GridSection, type, title, desc);
	s.addremove = true;
	s.sortable = true;
	s.nodescriptions = true;
	return s;
}

function values(o, list) {
	list.forEach(v => Array.isArray(v) ? o.value(v[0], v[1]) : o.value(v));
	return o;
}

return view.extend({
	load: () => Promise.all([ uci.load('apcluster_profile'), L.resolveDefault(callStatus(), {}), L.resolveDefault(callTimezones(), {}) ]),

	render([ , st, zones ]) {
		const m = new form.Map('apcluster_profile', _('Cluster profile'),
			_('Shared by all access points. A change is tested on this device first and then distributed. Names may use a-z, 0-9 and _ (at most 8 characters) and must be unique across all tables.'));
		const nodes = uci.sections('apcluster_profile', 'node').map(s => s['.name']);
		const networks = uci.sections('apcluster_profile', 'network').map(s => s['.name']).filter(n => n != 'lan');
		const only = (s, modalonly) => {
			const o = s.option(form.DynamicList, 'node', _('Access points'), _('Empty: all. "name": only there. "!name": everywhere else.'));
			nodes.forEach(n => { o.value(n); o.value('!' + n); });
			o.modalonly = modalonly;
		};
		let s, o;

		s = m.section(form.NamedSection, 'cluster', 'cluster', _('General'));
		s.addremove = true;
		o = s.option(form.Value, 'country', _('Country code'));
		o.datatype = 'rangelength(2,2)';
		o.placeholder = 'DE';
		// The zone's POSIX string goes along, which is what the system needs.
		o = values(s.option(form.ListValue, 'zonename', _('Time zone'), _('One for all access points. Empty: apcluster leaves the time zone alone.')),
			[ [ '', _('unchanged') ], ...Object.keys(zones).sort() ]);
		o.write = (sid, v) => {
			uci.set('apcluster_profile', sid, 'zonename', v);
			uci.set('apcluster_profile', sid, 'timezone', zones[v]?.tzstring ?? 'UTC0');
		};
		o.remove = sid => {
			uci.unset('apcluster_profile', sid, 'zonename');
			uci.unset('apcluster_profile', sid, 'timezone');
		};
		o = values(s.option(form.ListValue, 'management', _('Management network'), _('Where access points get their address and can be administered. Other networks are bridged only.')), [ 'lan', ...networks ]);
		o.default = 'lan';
		o = s.option(form.Value, 'address', _('Cluster address'), _('Optional. Always held by the current leader, e.g. 192.168.1.5/24.'));
		o.datatype = 'cidr4';

		o = s.option(form.Value, 'replan', _('Plan channels daily at'), _('Hour, e.g. 4. Empty: only on request. Moving radios disconnects clients for a moment.'));
		o.datatype = 'range(0,23)';

		o = s.option(form.Button, '_root_password', _('Root password'),
			uci.get('apcluster_profile', 'cluster', 'root_password') ? _('Shared by all access points.') : _('Not shared: every access point keeps its own.'));
		o.inputtitle = _('Set for all access points…');
		o.inputstyle = 'action';
		o.onclick = password_dialog;
		o = s.option(form.DynamicList, 'ssh_key', _('SSH keys'), _('Public keys for root on all access points, e.g. ssh-ed25519 AAAA… name. Keys put there by hand stay; a key taken out here goes from every access point.'));
		o.validate = (id, v) => !v || KEY.test(v) || _('One public key per entry, without options.');

		s = named_section(m, 'wifi', _('Wi-Fi'));
		o = s.option(form.Value, 'ssid', _('SSID'));
		o.datatype = 'maxlength(32)';
		o.rmempty = false;
		o = values(s.option(form.ListValue, 'network', _('Network')), [ 'lan', ...networks ]);
		o.default = 'lan';
		o = values(s.option(form.ListValue, 'encryption', _('Encryption')), [ [ 'psk2', 'WPA2' ], [ 'sae-mixed', 'WPA2/WPA3' ], [ 'sae', 'WPA3' ], [ 'owe', 'OWE' ], [ 'none', _('Open') ] ]);
		o.default = 'psk2';
		o = s.option(form.Value, 'key', _('Password'));
		o.password = true;
		o.datatype = 'rangelength(8,63)';
		o.modalonly = true;
		o.rmempty = false;
		[ 'psk2', 'sae-mixed', 'sae' ].forEach(e => o.depends('encryption', e));
		o = values(s.option(form.MultiValue, 'band', _('Bands'), _('Empty: 2.4 and 5 GHz')), BANDS);
		o = s.option(form.Flag, 'isolate', _('Isolate clients'), _('Clients reach the gateway only, on all access points.'));
		o.editable = true;
		o = s.option(form.Flag, 'ieee80211r', _('Fast roaming (802.11r)'));
		o.modalonly = true;
		o = s.option(form.DynamicList, 'allow_ip', _('Reachable despite isolation'), _('IP addresses, e.g. of a printer. The device must be wired or on a Wi-Fi without isolation.'));
		o.datatype = 'ip4addr("nomask")';
		o.depends('isolate', '1');
		o.modalonly = true;
		o = s.option(form.DynamicList, 'allow_mac', _('The same by MAC address'));
		o.datatype = 'macaddr';
		o.depends('isolate', '1');
		o.modalonly = true;
		only(s, true);
		o = s.option(form.Flag, 'disabled', _('Disabled'));
		o.editable = true;

		s = named_section(m, 'network', _('Networks'), _('One VLAN each. Section "lan" is optional and describes the untagged management network.'));
		o = s.option(form.Value, 'vlan', _('VLAN ID'));
		o.datatype = 'range(3,4094)';
		o = values(s.option(form.ListValue, 'gateway', _('Gateway')), [ [ 'external', _('External firewall') ], ...nodes ]);
		o.default = 'external';
		o = s.option(form.Value, 'gateway_ip', _('Gateway IP'), _('Needed for isolation, the MAC address is looked up automatically.'));
		o.datatype = 'ip4addr("nomask")';
		o.depends('gateway', 'external');
		o.modalonly = true;
		o = s.option(form.DynamicList, 'gateway_mac', _('Gateway MAC'), _('Only if the lookup by IP does not work.'));
		o.datatype = 'macaddr';
		o.depends('gateway', 'external');
		o.modalonly = true;
		const own = opt => { nodes.forEach(n => opt.depends('gateway', n)); opt.modalonly = true; return opt; };
		o = own(s.option(form.Value, 'subnet', _('Address'), _('Address of the gateway in this network, e.g. 10.20.0.1/24')));
		o.datatype = 'cidr4';
		o.rmempty = false;
		o = own(values(s.option(form.Value, 'uplink', _('Uplink'), _('Firewall zone to forward to')), [ [ 'wan', 'wan' ], [ 'wireguard', 'WireGuard' ], [ 'none', _('None') ] ]));
		o.default = 'wan';
		o = s.option(form.Value, 'wireguard', _('WireGuard file'), _('Name of the file in /etc/apcluster/wg/ on the gateway, without .conf. Default: name of the network.'));
		o.depends('uplink', 'wireguard');
		o.modalonly = true;

		s = named_section(m, 'node', _('Access points'), _('Only needed for names, exceptions and gateways. A name can also be given on the status page.'));
		o = s.option(form.Value, 'mac', _('MAC address'));
		o.datatype = 'macaddr';
		o.rmempty = false;
		(st?.nodes ?? []).forEach(n => o.value(n.id, `${n.id} (${n.name})`));
		o = s.option(form.Value, 'hostname', _('Name'), _('Its hostname. Letters, digits and -.'));
		o.datatype = 'hostname';
		o = s.option(form.DynamicList, 'trunk', _('Trunk ports'), _('Ports that carry all VLANs. Empty: all LAN ports.'));
		o = s.option(form.DynamicList, 'access', _('Access ports'), _('port:network, e.g. lan3:guest. DSA devices only.'));

		s = m.section(form.GridSection, 'radio', _('Radios'), _('Later entries win, so put exceptions last.'));
		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;
		o = values(s.option(form.ListValue, 'band', _('Band')), BANDS);
		o = s.option(form.DynamicList, 'channels', _('Allowed channels'), _('The planning picks from these.'));
		o.datatype = 'range(1,233)';
		o = s.option(form.Value, 'channel', _('Fixed channel'));
		o.datatype = 'range(1,233)';
		o = values(s.option(form.ListValue, 'width', _('Width'), _('At most; less where the radio cannot do it.')), [ [ '', _('Device default') ], [ '20', '20 MHz' ], [ '40', '40 MHz' ], [ '80', '80 MHz' ], [ '160', '160 MHz' ], [ '320', '320 MHz' ] ]);
		o = s.option(form.Value, 'txpower', _('Power (dBm)'));
		o.datatype = 'range(0,30)';
		only(s, false);

		return m.render();
	}
});
