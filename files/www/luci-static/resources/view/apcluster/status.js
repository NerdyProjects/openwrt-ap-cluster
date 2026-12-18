'use strict';
'require view';
'require rpc';
'require poll';
'require dom';
'require ui';

const callStatus = rpc.declare({ object: 'apcluster', method: 'status' });
const callPlan = rpc.declare({ object: 'apcluster', method: 'plan' });
const callAdopt = rpc.declare({ object: 'apcluster', method: 'adopt', params: [ 'mac' ] });
const callUpdate = rpc.declare({ object: 'apcluster', method: 'update' });
const callFirmwareCheck = rpc.declare({ object: 'apcluster', method: 'firmware_check' });
const callFirmware = rpc.declare({ object: 'apcluster', method: 'firmware', params: [ 'self' ] });
const callOwut = rpc.declare({ object: 'apcluster', method: 'owut', params: [ 'version', 'self' ] });
const callRename = rpc.declare({ object: 'apcluster', method: 'rename', params: [ 'mac', 'name' ] });
const FIRMWARE = '/tmp/apcluster-firmware.bin';

let refresh = () => {};	// draws the page again, set by the view
let fw = null;		// what firmware_check said about the uploaded image
let ow = { version: '', with_self: false };	// the owut form
// Names only from this device's own DHCP server, e.g. when opened on the main router.
const callLeases = rpc.declare({ object: 'luci-rpc', method: 'getDHCPLeases', expect: { '': {} } });

// Text from the network goes in as text, never as HTML: LuCI's E() and its table
// put a lone string in with innerHTML, and its table clones fragments, which
// loses their event handlers.
const text = v => document.createTextNode(v == null ? '' : `${v}`);
const node = v => v instanceof Node ? v : text(v);

function table(titles, rows, empty) {
	return E('table', { 'class': 'table' }, [
		E('tr', { 'class': 'tr table-titles' }, titles.map(x => E('th', { 'class': 'th' }, [ node(x) ]))),
		...(rows.length ? rows.map(r => E('tr', { 'class': 'tr' }, r.map(c => E('td', { 'class': 'td' }, [ node(c) ]))))
			: empty ? [ E('tr', { 'class': 'tr placeholder' }, E('td', { 'class': 'td', 'colspan': titles.length }, [ E('em', {}, [ text(empty) ]) ])) ] : [])
	]);
}

const opened = {};	// the "As a table" of these charts stays open while the page refreshes

// --- Channel picture of one radio's last scan --------------------------------
// One column per scanned channel: the strongest foreign network there. Dots: the
// cluster's own access points this radio hears. Shaded: the channels it uses.

const CSS = `
.apc-chart { --apc-foreign: #257de0; --apc-cluster: #f47230; --apc-own: rgba(127,127,127,.16);
	--apc-grid: rgba(127,127,127,.25); margin: .5em 0 1.5em; position: relative; max-width: 760px; }
:root[data-darkmode="true"] .apc-chart { --apc-foreign: #338ced; --apc-cluster: #e76624; }
@media (prefers-color-scheme: dark) { :root:not([data-darkmode="false"]) .apc-chart { --apc-foreign: #338ced; --apc-cluster: #e76624; } }
.apc-chart h4 { margin: 0 0 .3em; font-size: 100%; }
.apc-chart .apc-sub { opacity: .75; font-weight: normal; }
.apc-plot { position: relative; height: 140px; margin-top: 1.6em; margin-left: 52px; border-bottom: 1px solid var(--apc-grid); display: flex; align-items: stretch; }
.apc-grid { position: absolute; left: -52px; right: 0; border-top: 1px solid var(--apc-grid); font-size: 11px; opacity: .8; }
.apc-grid span { position: absolute; left: 0; top: -.7em; width: 44px; text-align: right; }
.apc-unit { position: absolute; left: -52px; top: -1.4em; width: 44px; text-align: right; font-size: 11px; opacity: .8; }
.apc-slot { flex: 1 1 0; position: relative; max-width: 28px; margin: 0 1px; outline: none; }
.apc-slot.own { background: var(--apc-own); }
.apc-slot:hover, .apc-slot:focus { background: rgba(127,127,127,.28); }
.apc-bar { position: absolute; bottom: 0; left: 50%; transform: translateX(-50%); width: 70%; max-width: 24px;
	background: var(--apc-foreign); border-radius: 4px 4px 0 0; }
.apc-dot { position: absolute; left: 50%; width: 10px; height: 10px; margin: -5px 0 0 -5px; border-radius: 50%;
	background: var(--apc-cluster); box-shadow: 0 0 0 2px var(--background-color-high, #fff); }
.apc-axis { display: flex; margin-left: 52px; font-size: 10px; opacity: .8; }
.apc-axis span { flex: 1 1 0; max-width: 28px; margin: 0 1px; text-align: center; }
.apc-axis span.own { font-weight: bold; opacity: 1; }
.apc-legend { margin: .4em 0 0 52px; font-size: 12px; display: flex; gap: 1.2em; flex-wrap: wrap; }
.apc-key { display: inline-block; width: 10px; height: 10px; margin-right: .35em; vertical-align: -1px; }
.apc-tip { position: absolute; z-index: 10; pointer-events: none; padding: .4em .6em; border-radius: 4px; font-size: 12px;
	background: var(--background-color-high, #fff); color: inherit; box-shadow: 0 2px 8px rgba(0,0,0,.25); white-space: nowrap; }
.apc-tip strong { font-size: 13px; }
.apc-chart details { margin: .4em 0 0 52px; font-size: 12px; }
`;

const DBM_MIN = -95, DBM_MAX = -20;
const height = dbm => Math.max(0, Math.min(1, (dbm - DBM_MIN) / (DBM_MAX - DBM_MIN))) * 100;

function freq(band, ch) {
	return band == '2g' ? (ch == 14 ? 2484 : 2407 + 5 * ch) : (band == '6g' ? 5950 : 5000) + 5 * ch;
}

// The channels a radio uses: on 5 and 6 GHz its whole block, as in plan.uc; on
// 2.4 GHz, where every channel overlaps its neighbours, the one it is on.
function occupied(band, ch, width) {
	if (band == '2g')
		return c => c == ch;
	const first = band == '6g' ? 1 : ch >= 149 ? 149 : ch >= 100 ? 100 : 36;
	const low = freq(band, first) - 10 + Math.floor((ch - first) * 5 / width) * width;
	return c => freq(band, c) > low && freq(band, c) < low + width;
}

function channel_chart(n, r, st, peer) {
	const scan = r.scan;
	const channels = [ ...new Set([ ...(scan.channels ?? []), ...Object.keys(scan.busy ?? {}).map(Number), r.channel ]) ]
		.filter(c => c != null).sort((a, b) => a - b);
	const own = occupied(r.band, r.channel, r.width || 20);

	// Cluster radios this one hears, on the channel they use.
	const neighbours = {};
	for (const [ key, dbm ] of Object.entries(scan.heard ?? {})) {
		const [ id, name ] = key.split('/');
		const other = st.nodes.find(x => x.id == id)?.radios?.find(x => x.name == name);
		if (other?.channel)
			(neighbours[other.channel] ??= []).push({ name: peer(key), dbm });
	}

	const tip = E('div', { 'class': 'apc-tip', 'style': 'display:none' });
	const show = (slot, c) => {
		const [ count, best ] = scan.networks?.[c] ?? [ 0, null ];
		const lines = [ E('strong', {}, [ text(_('Channel %d').format(c)) ]) ];
		lines.push(E('div', {}, [ text(count ? _('%d foreign networks, strongest %d dBm').format(count, best) : _('no foreign networks')) ]));
		for (const nb of neighbours[c] ?? [])
			lines.push(E('div', {}, [ text(`${nb.name}: ${nb.dbm} dBm`) ]));
		if (scan.busy?.[c] != null)
			lines.push(E('div', { 'style': 'opacity:.75' }, _('Load sample while scanning: %d %%').format(scan.busy[c])));
		if (own(c))
			lines.push(E('div', { 'style': 'opacity:.75' }, _('used by this radio')));
		dom.content(tip, lines);
		tip.style.display = '';
		tip.style.left = `${slot.offsetLeft + 52 + slot.offsetWidth + 6}px`;
		tip.style.top = '1.5em';
	};
	const hide = () => tip.style.display = 'none';

	const slots = channels.map(c => {
		const marks = [];
		const net = scan.networks?.[c];
		if (net)
			marks.push(E('div', { 'class': 'apc-bar', 'style': `height:${height(net[1])}%` }));
		for (const nb of neighbours[c] ?? [])
			marks.push(E('div', { 'class': 'apc-dot', 'style': `top:max(6px, ${100 - height(nb.dbm)}%)` }));
		const slot = E('div', { 'class': own(c) ? 'apc-slot own' : 'apc-slot', 'tabindex': 0,
			'aria-label': _('Channel %d').format(c) }, marks);
		slot.addEventListener('pointerenter', () => show(slot, c));
		slot.addEventListener('focus', () => show(slot, c));
		slot.addEventListener('pointerleave', hide);
		slot.addEventListener('blur', hide);
		return slot;
	});

	const grid = [ -90, -70, -50, -30 ].map(v => E('div', { 'class': 'apc-grid', 'style': `bottom:${height(v)}%` }, E('span', {}, `${v}`)));
	grid.push(E('div', { 'class': 'apc-unit' }, 'dBm'));
	const age = scan.at != null && n.uptime != null ? Math.max(0, n.uptime - scan.at + (n.age ?? 0)) : null;
	const band = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' }[r.band] ?? r.band;
	const rows = channels.map(c => [ c, scan.networks?.[c]?.[0] ?? 0, scan.networks?.[c] ? `${scan.networks[c][1]} dBm` : '-',
		(neighbours[c] ?? []).map(nb => `${nb.name} ${nb.dbm} dBm`).join(', ') || '-',
		scan.busy?.[c] != null ? `${scan.busy[c]} %` : '-' ]);

	return E('div', { 'class': 'apc-chart' }, [
		E('h4', {}, [ text(`${n.name} · ${band} · ` + _('channel %d, %d MHz').format(r.channel, r.width)),
			E('span', { 'class': 'apc-sub' }, [ text(age != null ? ' · ' + _('scanned %s ago').format('%t'.format(age)) : '') ]) ]),
		E('div', { 'class': 'apc-plot' }, [ ...grid, ...slots ]),
		E('div', { 'class': 'apc-axis' }, channels.map(c => E('span', { 'class': own(c) ? 'own' : '' }, `${c}`))),
		E('div', { 'class': 'apc-legend' }, [
			E('span', {}, [ E('span', { 'class': 'apc-key', 'style': 'background:var(--apc-foreign);border-radius:2px' }), _('strongest foreign network') ]),
			E('span', {}, [ E('span', { 'class': 'apc-key', 'style': 'background:var(--apc-cluster);border-radius:50%' }), _('access point of the cluster') ]),
			E('span', {}, [ E('span', { 'class': 'apc-key', 'style': 'background:var(--apc-own)' }), _('channels of this radio') ])
		]),
		E('details', { 'open': opened[`${n.id}/${r.name}`] ? '' : null, 'toggle': ev => opened[`${n.id}/${r.name}`] = ev.target.open },
			[ E('summary', {}, _('As a table')),
			table([ _('Channel'), _('Foreign networks'), _('Strongest'), _('Cluster'), _('Load sample') ], rows, '') ]),
		tip
	]);
}

// --- Updates ------------------------------------------------------------------

function notify_error(r) {
	if (r?.error)
		ui.addNotification(null, E('p', {}, [ text(r.error) ]), 'warning');
	return r;
}

// A name for an access point: its hostname, kept in the profile.
function rename_dialog(n) {
	const input = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'value': n.name ?? '' });
	const save = () => callRename(n.id, input.value.trim()).then(r => {
		ui.hideModal();
		notify_error(r);
		refresh();
	});
	ui.showModal(_('Rename %s').format(n.name).replace(/[<>&]/g, ''), [
		E('p', {}, _('Letters, digits and -. The access point takes it as its hostname; it is kept in the profile.')),
		E('p', {}, input),
		E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')), ' ',
			E('button', { 'class': 'btn cbi-button-positive', 'click': ui.createHandlerFn(null, save) }, _('Rename'))
		])
	]);
	input.focus();
}

function rollout_line(st) {
	const r = st.rollout;
	if (!r)
		return '';
	const done = r.done.join(', ') || '-';
	const line = r.finished
		? (r.error ? _('%s stopped: %s. Done before: %s.').format(r.kind, r.error, done) : _('%s done: %s.').format(r.kind, done))
		: _('%s running, now %s. Done: %s. Next: %s.').format(r.kind, r.current ?? '-', done, r.left.join(', ') || '-');
	return E('p', { 'class': `alert-message ${r.error ? 'warning' : 'notice'}` }, [ document.createTextNode(line) ]);
}

function update_button(st) {
	const behind = st.nodes.filter(n => !n.self && n.version != st.version);
	if (!behind.length || (st.rollout && !st.rollout.finished))
		return '';
	return E('p', {}, [
		E('button', { 'class': 'btn cbi-button-action', 'click': ui.createHandlerFn(null, () => callUpdate().then(notify_error).then(refresh)) },
			_('Install version %s on %d other access points').format(st.version, behind.length)),
		' ', _('One after another; each keeps its key and profile.')
	]);
}

function upload_firmware() {
	return ui.uploadFile(FIRMWARE)
		.then(() => callFirmwareCheck())
		.then(r => { fw = r; refresh(); })
		.catch(e => ui.addNotification(null, E('p', {}, [ text(e.message ?? e) ]), 'warning'));
}

function owut_part(st) {
	const without = st.nodes.filter(n => !n.owut).map(n => n.name);
	const input = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'style': 'width:12em', 'value': ow.version,
		'placeholder': _('installed release'), 'input': ev => ow.version = ev.target.value.trim() });
	const box = E('input', { 'type': 'checkbox', 'change': ev => ow.with_self = ev.target.checked });
	box.checked = ow.with_self;
	return E([], [
		E('h4', {}, _('With owut')),
		E('p', {}, _('Every access point has its own image built by the Firmware Selector\'s server, for its model and with its packages, and installs it with settings kept. Without a version it stays at its release and takes the newest build. Needs the owut package and internet access on every access point; one without changes is skipped.')),
		without.length ? E('p', { 'class': 'alert-message warning' }, _('owut is not installed on: %s').format(without.join(', '))) : '',
		E('p', {}, [ _('Version') + ' ', input, ' ',
			E('label', {}, [ box, ' ', _('This access point too, as the last one') ]), ' ',
			E('button', { 'class': 'btn cbi-button-negative', 'disabled': without.length ? '' : null,
				'click': ui.createHandlerFn(null, () => callOwut(ow.version, ow.with_self).then(notify_error).then(refresh)) },
				_('Upgrade one after another')) ])
	]);
}

function firmware_section(st) {
	const upload = E('button', { 'class': 'btn cbi-button-action', 'click': ui.createHandlerFn(null, upload_firmware) }, _('Upload image…'));
	const head = [ E('h3', _('Firmware')),
		E('p', {}, _('Access points are updated one after another. If one does not come back, the rest is left alone.')) ];
	if (st.rollout && !st.rollout.finished)
		return E([], head);
	const parts = [ E('h4', {}, _('With an image')),
		E('p', {}, _('A sysupgrade image goes to every access point of the models it is made for, and settings are kept. It must contain the packages apcluster needs (build it with the same package list), otherwise the first access point comes back without it.')) ];
	const done = () => E('div', { 'class': 'apc-form' }, [ ...head, owut_part(st), ...parts ]);
	if (!fw || fw.error) {
		if (fw?.error)
			parts.push(E('p', { 'class': 'alert-message warning' }, [ text(fw.error) ]));
		parts.push(E('p', {}, upload));
		return done();
	}
	const v = fw.version ?? {}, me = st.nodes.find(n => n.self);
	const fits = fw.nodes.filter(n => n.fits && n.id != me?.id);
	const mine = fw.nodes.find(n => n.id == me?.id)?.fits;
	const box = E('input', { 'type': 'checkbox', 'change': ev => fw.with_self = ev.target.checked });
	box.checked = !!fw.with_self;
	parts.push(E('p', {}, [ text(_('Image: %s %s (%s), for %s').format(v.dist ?? '?', v.version ?? '?', v.revision ?? '?', fw.supported.join(', '))) ]));
	parts.push(table([ _('Access point'), _('Model'), _('Firmware now'), _('Gets the image') ],
		fw.nodes.map(n => [ n.name, n.board ?? '-', n.release ?? '-', !n.fits ? _('no, other model') : n.id == me?.id ? _('only if chosen below, as the last one') : _('yes') ]), ''));
	parts.push(E('p', {}, [
		mine ? E('label', {}, [ box, ' ', _('This access point too, as the last one') ]) : '', ' ',
		E('button', { 'class': 'btn cbi-button-negative', 'disabled': fits.length || mine ? null : '',
			'click': ui.createHandlerFn(null, () => callFirmware(!!fw.with_self).then(notify_error).then(() => { fw = null; refresh(); })) },
			_('Flash one after another')),
		' ', E('button', { 'class': 'btn', 'click': () => { fw = null; refresh(); } }, _('Cancel'))
	]));
	return done();
}

function adopt(c) {
	return callAdopt(c.mac).then(notify_error).then(() => refresh());
}

// Devices that announce themselves are not authenticated: only adopt your own.
function waiting(st) {
	const rows = (st.candidates ?? []).map(c => [ c.mac, c.model ?? '-', c.hostname ?? '-', c.address,
		c.open ? E('strong', {}, _('open, no password')) : _('SSH key only'),
		c.conflict ? E('strong', {}, [ text(_('announced from two addresses, not adopted')) ]) :
		c.adopting ? E('em', _('Installing…'))
			: E('button', { 'class': 'btn cbi-button-apply', 'click': ui.createHandlerFn(null, adopt, c) },
				c.result ? `${_('Adopt')} (${c.result})` : _('Adopt')) ]);
	if (!rows.length)
		return '';
	return E([], [
		E('h3', _('Waiting for adoption')),
		E('p', {}, _('These devices ask to join. Adopting one gives it the cluster key and with it all Wi-Fi passwords, so check the MAC address and model first. An open device can be changed by anyone on the network until it is adopted, so adopt it soon.')),
		table([ _('MAC'), _('Model'), _('Hostname'), _('Address'), _('Login'), '' ], rows, '')
	]);
}

// Other access points that heard a client's probe requests, strongest first.
function also_heard(st, at, mac) {
	const bands = { '2g': '2.4', '5g': '5', '6g': '6' }, seen = [];
	for (const n of st.nodes)
		for (const [ band, [ dbm, ago ] ] of Object.entries(n.id != at.id ? n.sightings?.[mac] ?? {} : {}))
			seen.push({ text: `${n.name} ${dbm} dBm (${bands[band] ?? band} GHz, ${'%t'.format(ago)})`, dbm });
	return seen.sort((a, b) => b.dbm - a.dbm).map(x => x.text).join(', ') || '-';
}

function render(st, leases) {
	if (!st?.nodes)
		return E('p', { 'class': 'alert-message warning' }, _('The cluster service is not running.'));

	const names = {};
	for (const l of [ ...(leases?.dhcp_leases ?? []), ...(leases?.dhcp6_leases ?? []) ])
		if (l.macaddr && l.hostname)
			names[l.macaddr.toLowerCase()] = l.hostname;
	const label = n => E('span', {}, [ (n.address && !n.self) ? E('a', { href: `http://${n.address}/` }, [ text(n.name) ]) : text(n.name), ' ',
		E('button', { 'class': 'btn cbi-button', 'style': 'padding:0 .4em;line-height:1.4', 'title': _('Rename'),
			'click': ev => { ev.preventDefault(); rename_dialog(n); } }, '✎') ]);
	const nodes = [], cells = [], clients = [], radios = [], charts = [];
	const percent = v => v == null ? '-' : `${v} %`;
	const bits = v => v == null ? '-' : '%1000.1mbit/s'.format(v);
	const bytes = v => v == null ? '-' : '%1024.1mB'.format(v);
	const pair = (f, rx, tx) => `${f(rx)} / ${f(tx)}`;
	const peer = key => { const n = st.nodes.find(n => n.id == key.split('/')[0]); return n ? n.name : key; };

	for (const n of st.nodes) {
		nodes.push([ label(n), n.model ?? '-', n.leader ? _('Leader') : '-',
			n.rev < 0 ? '-' : `${n.rev}${n.applied ? '' : ' (' + _('not applied') + ')'}`,
			n.version == st.version ? n.version : E('strong', { 'title': _('differs from this access point') }, n.version ?? _('older')),
			n.release ?? '-', '%t'.format(n.uptime ?? 0), _('%d s ago').format(n.age) ]);
		for (const r of n.radios ?? []) {
			radios.push([ n.name, `${r.channel} (${r.width} MHz)`, percent(r.busy), percent(r.own) ]);
			if (r.scan)
				charts.push(channel_chart(n, r, st, peer));
		}
		for (const w of n.wifi ?? []) {
			cells.push([ n.name, w.ssid, `${w.channel} (${w.freq} MHz)`,
				w.count ?? w.clients.length ]);
			for (const c of w.clients)
				clients.push([ names[c.mac.toLowerCase()] ?? '-', c.mac, w.ssid, n.name, `${c.signal} dBm`,
					also_heard(st, n, c.mac),
					pair(bits, c.rx, c.tx), pair(bits, c.rx_bps, c.tx_bps), pair(bytes, c.rx_bytes, c.tx_bytes) ]);
		}
	}

	const trimmed = st.nodes.filter(n => n.trimmed).map(n => n.trimmed == 'clients'
		? _('%s has too many clients to report them all; only their number is shown.').format(n.name)
		: _('%s has too many clients to report which ones it hears from other access points.').format(n.name));

	return E([], [
		...(st.warnings ?? []).map(w => E('p', { 'class': 'alert-message warning' }, [ text(w) ])),
		...trimmed.map(w => E('p', { 'class': 'alert-message notice' }, [ text(w) ])),
		st.trial == null ? '' : E('p', { 'class': 'alert-message notice' },
			_('Testing a change, it is undone in %d s if no other node answers.').format(Math.max(st.trial, 0))),
		waiting(st),
		E('h3', _('Access points')),
		table([ _('Name'), _('Model'), _('Role'), _('Revision'), _('Program'), _('Firmware'), _('Uptime'), _('Seen') ], nodes, _('No nodes')),
		rollout_line(st),
		update_button(st),
		E('h3', _('Radios')),
		table([ _('Access point'), _('Channel'), _('Busy'), _('Own traffic') ], radios, _('No active radios')),
		E('p', {}, _('Busy is the share of time the channel in use was occupied, measured continuously. The pictures below show what each radio found at its last scan.')),
		...charts,
		E('p', {}, [
			E('button', { 'class': 'btn cbi-button-action', 'disabled': st.planning == null ? null : '', 'click': ui.createHandlerFn(this, callPlan) }, _('Plan channels')),
			' ', st.planning != null ? _('Access points are scanning, %d s left.').format(st.planning)
				: st.last_plan ? _('Last plan: %d radios moved.').format(st.last_plan.moved) : ''
		]),
		E('h3', _('Networks')),
		table([ _('Access point'), _('SSID'), _('Channel'), _('Clients') ], cells, _('No active Wi-Fi')),
		firmware_section(st),
		E('h3', _('Clients')),
		E('p', {}, _('RX is what the access point receives from the client, TX what it sends to it. Throughput is the average over the last 10 seconds. "Also heard by" lists other access points that caught the client looking around on their channel in the last two minutes.')),
		table([ _('Host'), _('MAC'), _('SSID'), _('Access point'), _('Signal'), _('Also heard by'), _('Link rate RX / TX'), _('Throughput RX / TX'), _('Total RX / TX') ], clients, _('No clients'))
	]);
}

const load = () => Promise.all([ L.resolveDefault(callStatus(), null), L.resolveDefault(callLeases(), {}) ]);

return view.extend({
	load,
	render([ st, leases ]) {
		document.head.appendChild(E('style', {}, CSS));
		const box = E('div', {}, render(st, leases));
		// Not while someone fills in a form: drawing anew would take the input away.
		refresh = () => document.activeElement?.matches?.('.apc-form input[type=text]') ? Promise.resolve()
			: load().then(([ s, l ]) => dom.content(box, render(s, l)));
		poll.add(refresh, 5);
		return E([], [ E('h2', _('AP Cluster')), box ]);
	},
	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
