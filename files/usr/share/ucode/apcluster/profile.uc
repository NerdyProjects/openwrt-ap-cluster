// Reads and validates /etc/config/apcluster_profile. No side effects.
'use strict';

import { HASH, KEY } from 'apcluster.access';

const NAME = /^[a-z0-9_]{1,8}$/;	// becomes part of interface and zone names
const MACADDR = /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/;
const CIDR4 = /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/([0-9]|[12][0-9]|30)$/;
const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const ZONENAME = /^[A-Za-z0-9_+\/-]{1,64}$/, POSIX_TZ = /^[A-Za-z0-9<>+,.:\/-]{1,64}$/;

function is_ipv4(s) {
	return length(iptoarr(s)) == 4;
}

function is_cidr4(s) {
	return match(s, CIDR4) && is_ipv4(split(s, "/")[0]);
}

// UCI lets users write a single value as option or list; always return an array.
function list(v) {
	return v == null ? [] : type(v) == "array" ? v : split(trim(v), /[ \t]+/);
}

function enabled(v) {
	return v in [ "1", "on", "true", "yes" ];
}

function check_wifi(w, networks) {
	if (!w.ssid || length(w.ssid) > 32)
		return "ssid missing or longer than 32 bytes";
	if (!networks[w.network])
		return `unknown network '${w.network}'`;
	// Printable ASCII: the key goes into hostapd's configuration on every node.
	// WPA2 takes 8 to 63 characters or 64 hex digits, SAE passwords may be longer.
	if (!(w.encryption in [ "none", "owe" ])) {
		let k = w.key ?? "", sae = substr(w.encryption, 0, 3) == "sae" && w.encryption != "sae-mixed";
		if (!match(k, /^[ -~]+$/) || length(k) < 8 || (length(k) > 63 && !match(k, /^[0-9A-Fa-f]{64}$/) && !(sae && length(k) <= 128)))
			return "key must have 8 to 63 printable characters (or 64 hex digits)";
	}
	for (let ip in w.allow_ip)
		if (!is_ipv4(ip))
			return `allow_ip '${ip}' is not an IPv4 address`;
	for (let b in w.band)
		if (!(b in [ "2g", "5g", "6g" ]))
			return `unknown band '${b}'`;
}

function check_network(n, nodes, vlans) {
	if (n.gateway_ip && !is_ipv4(n.gateway_ip))
		return "gateway_ip must look like 10.20.0.1";
	if (n.name == "lan")
		return n.vlan ? "'lan' is the untagged management network and takes no vlan" : null;
	let vid = match(n.vlan ?? "", /^[0-9]+$/) ? int(n.vlan) : 0;
	if (!(vid >= 3 && vid <= 4094))
		return "vlan must be a number between 3 and 4094";
	n.vlan = `${vid}`;
	if (vlans[vid])
		return `vlan ${vid} is already used by '${vlans[vid]}'`;
	vlans[vid] = n.name;
	if (n.gateway == "external")
		return null;
	if (!nodes[n.gateway])
		return `gateway '${n.gateway}' is neither 'external' nor a node`;
	if (!is_cidr4(n.subnet))
		return "subnet must look like 10.20.0.1/24";
	n.gateway_ip = split(n.subnet, "/")[0];
}

// Returns { cluster, networks, wifis, radios, channels, nodes, errors }.
// A profile with errors must never be published or applied.
function load(cursor) {
	let p = { cluster: {}, networks: {}, wifis: [], radios: [], channels: {}, nodes: {}, errors: [] };
	let vlans = {};
	let fail = (s, msg) => push(p.errors, `${s[".type"]} '${s[".name"]}': ${msg}`);

	if (!cursor.load("apcluster_profile")) {
		push(p.errors, "profile is not valid UCI syntax");
		return p;
	}

	let sections = values(cursor.get_all("apcluster_profile") ?? {});

	for (let s in sections) {
		let name = s[".name"];
		if (s[".type"] in [ "network", "wifi", "node" ] && !match(name, NAME)) {
			fail(s, "name must be 1-8 characters of a-z, 0-9 and _");
			continue;
		}
		switch (s[".type"]) {
		case "cluster":
			p.cluster = s;
			if (s.address && !is_cidr4(s.address))
				fail(s, "address must look like 192.168.1.5/24");
			if (s.replan != null && !match(s.replan, /^([01]?[0-9]|2[0-3])$/))
				fail(s, "replan must be an hour from 0 to 23");
			if (s.zonename != null && (!match(s.zonename, ZONENAME) || !match(s.timezone ?? "", POSIX_TZ)))
				fail(s, "zonename needs a matching timezone, choose it in LuCI");
			// These end up in /etc/shadow and authorized_keys of every node.
			if (s.root_password != null && !match(s.root_password, HASH))
				fail(s, "root_password must be a crypt hash such as $5$..., set it in LuCI");
			for (let k in (type(s.ssh_key) == "array" ? s.ssh_key : s.ssh_key != null ? [ s.ssh_key ] : []))
				if (!match(k, KEY))
					fail(s, "ssh_key must be one public key per entry, like ssh-ed25519 AAAA... name");
			break;
		case "network":
			p.networks[name] = { ...s, name, gateway: s.gateway ?? "external",
				gateway_mac: map(list(s.gateway_mac), lc), uplink: s.uplink ?? "wan" };
			break;
		case "wifi":
			push(p.wifis, { ...s, name, network: s.network ?? "lan",
				encryption: s.encryption ?? "psk2", band: s.band ? list(s.band) : [ "2g", "5g" ],
				node: list(s.node), allow_mac: map(list(s.allow_mac), lc), allow_ip: list(s.allow_ip) });
			break;
		case "radio":
			push(p.radios, { ...s, node: list(s.node), channels: s.channels ? map(list(s.channels), c => int(c)) : null });
			// Channel numbers mean nothing without their band.
			let fits = { "2g": c => c >= 1 && c <= 14, "5g": c => c >= 32 && c <= 177, "6g": c => c >= 1 && c <= 233 }[s.band];
			if ((s.channels || s.channel) && !fits)
				fail(s, "channel and channels need a band: 2g, 5g or 6g");
			else if (length(filter([ ...(p.radios[-1].channels ?? []), ...(s.channel ? [ int(s.channel) ] : []) ], c => !fits(c))))
				fail(s, `channels must be channel numbers of ${s.band}`);
			if (s.width != null && !(s.width in [ "20", "40", "80", "160", "320" ]))
				fail(s, "width must be 20, 40, 80, 160 or 320");
			break;
		case "channel":		// written by the channel planning
			p.channels[`${lc(s.mac)}/${s.radio}`] = int(s.channel);
			break;
		case "node":
			p.nodes[name] = { ...s, name, mac: lc(s.mac ?? ""), trunk: list(s.trunk), access: list(s.access) };
			if (!match(p.nodes[name].mac, MACADDR))
				fail(s, "mac missing or malformed");
			if (s.hostname != null && !match(s.hostname, HOSTNAME))
				fail(s, "hostname may use letters, digits and - (at most 63)");
			break;
		default:
			fail(s, "unknown section type");
		}
	}

	p.networks.lan ??= { ".type": "network", ".name": "lan", name: "lan", gateway: "external", gateway_mac: [] };

	for (let name, n in p.networks) {
		let err = check_network(n, p.nodes, vlans);
		if (err)
			fail(n, err);
	}
	for (let w in p.wifis) {
		let err = check_wifi(w, p.networks);
		if (err)
			fail(w, err);
	}
	for (let name, nd in p.nodes)
		for (let a in nd.access) {
			let m = match(a, /^[^:]+:(.+)$/);
			if (!m || m[1] == "lan" || !p.networks[m[1]])
				fail(nd, `access '${a}' needs a network of the profile other than lan`);
		}
	let management = p.cluster.management;
	if (management && !p.networks[management])
		fail(p.cluster, `management: unknown network '${management}'`);
	// MACs end up in an nftables script, so nothing unchecked may pass.
	for (let s in [ ...values(p.networks), ...p.wifis ])
		for (let mac in [ ...(s.gateway_mac ?? []), ...(s.allow_mac ?? []) ])
			if (!match(mac, MACADDR))
				fail(s, `malformed MAC '${mac}'`);
	return p;
}

// Evaluates a node list: empty = everywhere, "a b" = only there, "!a" = all but a.
function applies(nodes, me) {
	let only = filter(nodes, n => ord(n) != 33);
	return !(("!" + me) in nodes) && (!length(only) || me in only);
}

// What the profile says about the channel of a band: { channel } if it is fixed,
// { allowed } if it is planned. The last matching section wins.
function channel_choice(p, me, band) {
	let choice = {};
	for (let r in p.radios)
		if ((!r.band || r.band == band) && applies(r.node, me) && (r.channel || length(r.channels)))
			choice = length(r.channels) ? { allowed: r.channels } : { channel: r.channel };
	return choice;
}

export { load, applies, enabled, list, channel_choice };
