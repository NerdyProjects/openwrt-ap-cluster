// Collects what this AP reports about itself. Everything lives in RAM only.
// Directions are those of the AP, as hostapd counts: rx comes from the client.
'use strict';

let last = {};	// "ifname/mac" -> byte counters at the previous call

function ms() {
	let c = clock(true);
	return c[0] * 1000 + int(c[1] / 1000000);
}

// Throughput in bit/s since the previous call; null after a reconnect or at first.
function throughput(prev, now) {
	if (!prev || now.t <= prev.t || type(now.rx) != "int" || type(now.tx) != "int" || now.rx < prev.rx || now.tx < prev.tx)
		return [ null, null ];
	let s = (now.t - prev.t) / 1000.0;
	return [ int((now.rx - prev.rx) * 8 / s), int((now.tx - prev.tx) * 8 / s) ];
}

// One entry per BSS, including those the cluster does not manage. Per client:
// link rates (rx, tx) and throughput (rx_bps, tx_bps) in bit/s, totals in bytes.
function wifi(ubus) {
	let out = [], seen = {}, t = ms();
	for (let obj in filter(ubus.list(), o => index(o, "hostapd.") == 0)) {
		let st = ubus.call(obj, "get_status");
		if (!st?.ssid)
			continue;
		let ifname = substr(obj, 8), clients = [];
		for (let mac, c in ubus.call(obj, "get_clients")?.clients) {
			if (!c.assoc)
				continue;
			let key = `${ifname}/${mac}`, bytes = { t, rx: c.bytes?.rx, tx: c.bytes?.tx };
			let bps = throughput(last[key], bytes);
			seen[key] = bytes;
			push(clients, { mac, signal: c.signal, rx: c.rate?.rx, tx: c.rate?.tx,
				rx_bytes: bytes.rx, tx_bytes: bytes.tx, rx_bps: bps[0], tx_bps: bps[1] });
		}
		push(out, { ifname, ssid: st.ssid, channel: st.channel, freq: st.freq, clients });
	}
	last = seen;	// gone clients are forgotten
	return out;
}

export { wifi };
