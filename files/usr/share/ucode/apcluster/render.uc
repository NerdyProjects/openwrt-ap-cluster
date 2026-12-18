// Translates the neutral profile into UCI for this particular device.
// Rule: only sections named "cl_*" are created or removed. The few exceptions
// (radio options, the device and protocol of lan) are marked with "FOREIGN".
// Interfaces and zones of a network are "cl_<network>"; all other sections carry
// an upper-case tag ("cl_VLAN30", "cl_WG_vpn"), which a network name cannot have.
'use strict';

import { readfile } from 'fs';
import { applies, enabled, list, channel_choice } from 'apcluster.profile';

const CONFIGS = [ "network", "wireless", "firewall", "dhcp" ];
const WG_DIR = "/etc/apcluster/wg/";
const PORT = 5387;	// cluster protocol, UDP over IPv6 link-local on lan
const MAX_WIDTH = { "2g": 40, "5g": 160, "6g": 320 };	// per band, in MHz

let cur, warnings;

function warn(msg) {
	push(warnings, msg);
}

function sections(config, stype) {
	return filter(values(cur.get_all(config) ?? {}), s => s[".type"] == stype);
}

function foreign(s) {
	return substr(s[".name"], 0, 3) != "cl_";
}

function add(config, stype, name, options) {
	cur.set(config, name, stype);
	for (let k, v in options)
		if (v != null && (type(v) != "array" || length(v)))
			cur.set(config, name, k, v);
}

// Moves every interface from one device name to another (FOREIGN).
function rename_device(from, to) {
	for (let s in sections("network", "interface"))
		if (s.device == from)
			cur.set("network", s[".name"], "device", to);
}

function clean(bridge) {
	if (cur.get("network", "cl_VLAN1") || cur.get("network", "cl_vlan1"))	// the latter: older versions
		rename_device(bridge + ".1", bridge);
	if (cur.get("network", "lan", "cl_proto")) {
		if (cur.get("network", "lan", "proto") == "none")
			cur.set("network", "lan", "proto", cur.get("network", "lan", "cl_proto"));
		cur.delete("network", "lan", "cl_proto");
	}
	for (let config in CONFIGS)
		for (let name, s in cur.get_all(config) ?? {})
			if (!foreign(s))
				cur.delete(config, name);
}

// --- VLAN transport -------------------------------------------------------

// The user's own interface on this VLAN, if any (typically on the main router).
// Only bridges count: "wan.7" or "dsl0.7" is an uplink, never a client network.
function user_interface(vid, bridge) {
	let devs = [ `${bridge}.${vid}` ];
	for (let d in sections("network", "device"))
		if (d.type == "bridge" && length(filter(list(d.ports), p => match(p, /\.[0-9]+$/) && split(p, ".")[-1] == vid)))
			push(devs, d.name);
	for (let i in sections("network", "interface"))
		if (foreign(i) && i.device in devs)
			return i[".name"];
}

// Without this the kernel gives the device an IPv6 link-local address, and clients
// of any VLAN could talk to the AP itself.
function no_ipv6(p, net) {
	return p.cluster.management == net.name ? null : "0";
}

// DSA and plain NICs: one VLAN-filtering bridge, each VLAN is <bridge>.<vid>.
function dsa_transport(p, bridge, node) {
	let dev = filter(sections("network", "device"), d => d.name == bridge && d.type == "bridge")[0];
	if (!dev) {
		warn(`no bridge '${bridge}', cannot create VLANs`);
		return null;
	}

	let ports = list(dev.ports);
	let trunk = length(node?.trunk) ? node.trunk : ports;
	let access = {}, wireless = {};
	for (let a in node?.access) {
		let m = match(a, /^([^:]+):([a-z0-9_]+)$/);
		if (m && m[1] in ports && p.networks[m[2]] && m[2] != "lan")
			access[m[1]] = m[2];
		else
			warn(`access '${a}' ignored, expected <port>:<network of the profile other than lan>`);
	}
	// A Wi-Fi interface (typically mesh) joins the bridge later; netifd applies the
	// VLANs to it by its kernel name, so that name must be fixed in its wifi-iface.
	for (let p in trunk) {
		if (p in ports)
			continue;
		let w = filter(sections("wireless", "wifi-iface"), w => w.ifname == p || w[".name"] == p)[0];
		if (!w)
			warn(`trunk port '${p}' is neither part of ${bridge} nor a Wi-Fi interface`);
		else if (!w.ifname)
			warn(`trunk port '${p}': give wifi-iface '${w[".name"]}' an option ifname`);
		else if (!("lan" in list(w.network)))
			warn(`trunk port '${p}': wifi-iface '${w[".name"]}' must be in network 'lan'`);
		else
			wireless[w.ifname] = true;
	}

	let own = !length(filter(sections("network", "bridge-vlan"), v => v.device == bridge));
	if (own) {
		// The first bridge-vlan enables filtering, so untagged lan needs an entry too.
		add("network", "bridge-vlan", "cl_VLAN1", { device: bridge, vlan: "1",
			ports: map(filter(ports, p => !access[p]), p => p + ":u*") });
		rename_device(bridge, bridge + ".1");
		// The device's own <bridge>.<vid> interfaces need a bridge-vlan too, or
		// filtering drops their traffic: tagged on the trunk ports like the others.
		for (let i in sections("network", "interface")) {
			let m = foreign(i) && match(i.device ?? "", regexp(`^${replace(bridge, /[.-]/g, "\\$&")}\\.([0-9]+)$`));
			if (m && m[1] != "1")
				add("network", "bridge-vlan", "cl_VLAN" + m[1], { device: bridge, vlan: m[1],
					ports: map(filter(trunk, p => p in ports && !access[p]), p => p + ":t") });
		}
	}
	else if (length(access)) {
		warn("access ports ignored, this device has its own bridge VLANs");
		access = {};
	}

	return function(net) {
		if (length(filter(sections("network", "bridge-vlan"), v => v.device == bridge && v.vlan == net.vlan))) {
			warn(`VLAN ${net.vlan} already exists here without an interface, left alone`);
			return null;
		}
		add("network", "bridge-vlan", "cl_VLAN" + net.vlan, { device: bridge, vlan: net.vlan,
			ports: [
				...map(filter(trunk, p => p in ports && !access[p]), p => p + ":t"),
				...map(keys(wireless), p => p + ":t"),
				...map(filter(keys(access), p => access[p] == net.name), p => p + ":u*")
			] });
		add("network", "device", "cl_DEV" + net.vlan, { name: `${bridge}.${net.vlan}`, ipv6: no_ipv6(p, net) });
		return `${bridge}.${net.vlan}`;
	};
}

// Legacy swconfig: a switch VLAN plus one small bridge per VLAN.
function swconfig_transport(p, board, node) {
	let name, role;
	for (let sw, info in board.switch)
		for (let r in info.roles)
			if (r.role == "lan" && r.device) {
				name = sw;
				role = r;
			}
	if (!role) {
		warn("switch layout unknown, cannot create VLANs");
		return null;
	}

	// role.ports: "2 3 4 5 0" or "1 2 3 4 0t", CPU port last; role.device: "eth1" or "eth0.1"
	let all = split(role.ports, " ");
	let cpu = rtrim(pop(all), "tu");
	let base = split(role.device, ".")[0];
	let trunk = length(node?.trunk) ? node.trunk : all;
	let is_port = p => !!match(p, /^[0-9]+$/);

	if (length(node?.access))
		warn("access ports are not supported on swconfig devices");

	// option vlan is only a slot in the switch's VLAN table, which can be small;
	// the ID goes into vid. Slots in use by the device's own VLANs are skipped.
	let used = {}, vids = {}, slot = 0;
	for (let v in sections("network", "switch_vlan"))
		if (v.device == name) {
			used[v.vlan] = true;
			vids[v.vid ?? v.vlan] = true;
		}

	return function(net) {
		if (vids[net.vlan]) {
			warn(`VLAN ${net.vlan} already exists here without an interface, left alone`);
			return null;
		}
		while (used[`${++slot}`])
			;
		let br = "br-cl" + net.vlan;
		add("network", "switch_vlan", "cl_VLAN" + net.vlan, { device: name, vlan: `${slot}`, vid: net.vlan,
			ports: join(" ", map([ cpu, ...filter(trunk, is_port) ], p => p + "t")) });
		add("network", "device", "cl_BR" + net.vlan, { name: br, type: "bridge", ipv6: no_ipv6(p, net),
			ports: map([ base, ...filter(trunk, p => !is_port(p)) ], d => `${d}.${net.vlan}`) });
		return br;
	};
}

// --- Gateway role ---------------------------------------------------------

// Parses a wg-quick .conf. IPv6 is dropped on purpose: clients get IPv4 only,
// so nothing can bypass the tunnel.
function wireguard_conf(file) {
	let text = readfile(file);
	if (!text)
		return null;
	let conf = { peers: [], dns: [], addresses: [] }, sect;
	let v4 = s => filter(map(split(s, ","), a => trim(a)), a => a && index(a, ":") < 0);
	for (let line in split(text, "\n")) {
		let m = match(trim(line), /^\[([A-Za-z]+)\]/);
		if (m) {
			sect = lc(m[1]) == "peer" ? {} : conf;
			if (sect != conf)
				push(conf.peers, sect);
			continue;
		}
		m = match(trim(line), /^([A-Za-z]+)[ \t]*=[ \t]*([^#]*)/);
		if (!m || !sect)
			continue;
		let v = trim(m[2]);
		switch (lc(m[1])) {
		case "privatekey": conf.private_key = v; break;
		case "address": push(conf.addresses, ...v4(v)); break;
		case "dns": push(conf.dns, ...filter(v4(v), a => match(a, /^[0-9.]+$/))); break;
		case "mtu": conf.mtu = v; break;
		case "publickey": sect.public_key = v; break;
		case "presharedkey": sect.preshared_key = v; break;
		case "allowedips": sect.allowed_ips = [ ...(sect.allowed_ips ?? []), ...v4(v) ]; break;
		case "persistentkeepalive": sect.persistent_keepalive = v; break;
		case "endpoint":
			m = match(v, /^\[?([^]]+)\]?:([0-9]+)$/);
			sect.endpoint_host = m?.[1];
			sect.endpoint_port = m?.[2];
		}
	}
	return conf.private_key && length(conf.addresses) && length(conf.peers) ? conf : null;
}

// Brings up the tunnel and routes the network into it. Returns the DNS servers.
function wireguard_uplink(net, ifname) {
	let file = `${WG_DIR}${net.wireguard ?? net.name}.conf`;
	let conf = wireguard_conf(file);
	let wg = "cl_WG_" + net.name, table = `${10000 + int(net.vlan)}`;

	// Policy routing first: without a tunnel the network is offline, never on the WAN.
	add("network", "rule", "cl_RT_" + net.name, { in: ifname, lookup: table, priority: table });
	add("network", "rule", "cl_RD_" + net.name, { in: ifname, action: "unreachable", priority: `${20000 + int(net.vlan)}` });

	if (!conf) {
		warn(`${file} missing or incomplete, network '${net.name}' stays offline`);
		return null;
	}

	add("network", "interface", wg, { proto: "wireguard", private_key: conf.private_key,
		addresses: conf.addresses, mtu: conf.mtu, ip4table: table, nohostroute: "1" });
	let i = 0;
	for (let peer in conf.peers)
		add("network", "wireguard_" + wg, `cl_WP${i++}_${net.name}`, { ...peer, route_allowed_ips: "1",
			persistent_keepalive: peer.persistent_keepalive ?? "25" });

	add("firewall", "zone", wg, { name: wg, network: [ wg ], input: "REJECT", output: "ACCEPT",
		forward: "REJECT", masq: "1", mtu_fix: "1" });
	add("firewall", "forwarding", "cl_FW_" + net.name, { src: ifname, dest: wg });
	return length(conf.dns) ? conf.dns : [ "9.9.9.9" ];
}

function gateway(net, ifname) {
	let tunnel = net.uplink == "wireguard";
	let dns = tunnel ? wireguard_uplink(net, ifname) : null;

	// Clients reach DHCP (and DNS) on this router and nothing else on it.
	add("firewall", "zone", ifname, { name: ifname, network: [ ifname ], input: "REJECT", output: "ACCEPT", forward: "REJECT" });
	add("firewall", "rule", "cl_DH_" + net.name, { name: `${ifname} DHCP`, src: ifname, proto: "udp", dest_port: "67", family: "ipv4", target: "ACCEPT" });
	if (!tunnel)
		add("firewall", "rule", "cl_DN_" + net.name, { name: `${ifname} DNS`, src: ifname, proto: [ "tcp", "udp" ], dest_port: "53", target: "ACCEPT" });

	if (!tunnel && net.uplink != "none") {
		if (!length(filter(sections("firewall", "zone"), z => z.name == net.uplink)))
			warn(`network '${net.name}': no firewall zone '${net.uplink}' on this device`);
		add("firewall", "forwarding", "cl_FW_" + net.name, { src: ifname, dest: net.uplink });
	}

	// The pool: from a quarter of the subnet, at most 150, around the gateway's own address.
	let len = int(split(net.subnet, "/")[1]), hosts = 1 << (32 - len), ip = iptoarr(split(net.subnet, "/")[0]);
	let own = ((ip[0] << 24 | ip[1] << 16 | ip[2] << 8 | ip[3]) & (hosts - 1));
	let start = min(100, int(hosts / 4) || 1), limit = min(150, hosts - start - 1);
	if (own >= start && own < start + limit) {
		if (own - start >= start + limit - 1 - own)
			limit = own - start;
		else {
			limit = start + limit - 1 - own;
			start = own + 1;
		}
	}
	add("dhcp", "dhcp", ifname, { interface: ifname, start: `${start}`, limit: `${max(limit, 1)}`,
		leasetime: net.leasetime ?? "12h", dhcpv4: "server", dhcpv6: "disabled", ra: "disabled",
		dhcp_option: dns ? [ "6," + join(",", dns) ] : null });
}

// --- Networks and Wi-Fi ---------------------------------------------------

// Returns { network name -> UCI interface name on this device }.
function render_networks(p, me, board, bridge) {
	let node = p.nodes[me], out = { lan: "lan" }, transport;

	for (let name, net in p.networks) {
		if (name == "lan")
			continue;
		let user = user_interface(net.vlan, bridge);
		if (user) {
			out[name] = user;
			continue;
		}
		transport ??= (board.switch ? swconfig_transport(p, board, node) : dsa_transport(p, bridge, node)) ?? (() => null);
		let dev = transport(net);
		if (!dev)
			continue;

		let ifname = "cl_" + name, own = net.gateway == me;
		add("network", "interface", ifname, own
			? { device: dev, proto: "static", ipaddr: [ net.subnet ] }
			: { device: dev, proto: "none" });
		if (own)
			gateway(net, ifname);
		else	// bridged only, nothing on the AP itself answers here
			add("firewall", "zone", ifname, { name: ifname, network: [ ifname ], input: "REJECT", output: "ACCEPT", forward: "REJECT" });
		out[name] = ifname;
	}
	return out;
}

// Makes a plain AP reachable on the management network instead of lan. Returns the
// interface that carries the AP's address. The cluster itself always talks on
// untagged lan over link-local, otherwise a new AP could not be found.
function render_management(p, me, interfaces) {
	let name = p.cluster.management ?? "lan", ifname = interfaces[name];
	if (name == "lan")
		return "lan";
	if (!ifname) {
		warn(`management network '${name}' is not available, staying on lan`);
		return "lan";
	}
	if (p.networks[name].gateway == me || ifname != "cl_" + name)
		return ifname;		// has an address there anyway
	if (cur.get("network", "lan", "proto") != "dhcp")
		return "lan";		// a router keeps its own lan

	cur.set("network", ifname, "proto", "dhcp");
	cur.set("firewall", ifname, "input", "ACCEPT");
	cur.set("network", "lan", "proto", "none");	// FOREIGN, undone by clean()
	cur.set("network", "lan", "cl_proto", "dhcp");
	add("firewall", "rule", "cl_MG_hello", { name: "apcluster", src: "lan", family: "ipv6", proto: "udp", dest_port: `${PORT}`, target: "ACCEPT" });
	// Rollouts and adoption log in over link-local on lan: key-only, since adoption.
	add("firewall", "rule", "cl_MG_ssh", { name: "apcluster: SSH between nodes", src: "lan", family: "ipv6", proto: "tcp",
		src_ip: "fe80::/10", dest_port: "22", target: "ACCEPT" });
	add("firewall", "rule", "cl_MG_lan", { name: "apcluster: no management on lan", src: "lan", proto: [ "tcp", "udp" ], target: "REJECT" });
	return ifname;
}

// The profile's width is an upper limit. The result stays within the Wi-Fi
// generation of htmode (HT has no 80 MHz), the band and, if known, what the
// hardware reports: wifi-scripts takes any htmode as it is.
function htmode(dev, width, hw_width) {
	let m = match(dev.htmode, /^([A-Z]+)[0-9]+$/);
	if (!m)
		return null;
	let limit = min(MAX_WIDTH[dev.band] ?? 20, m[1] == "HT" ? 40 : m[1] == "EHT" ? 320 : 160, hw_width ?? 320);
	for (let w = int(width); w >= 20; w /= 2)
		if (w <= limit)
			return m[1] + w;
}

// Radio options are FOREIGN, but only touched if the profile names them.
function render_radio(dev, p, me, id, hw_width) {
	if (p.cluster.country)
		cur.set("wireless", dev[".name"], "country", p.cluster.country);
	for (let r in p.radios) {
		if (r.band && r.band != dev.band || !applies(r.node, me))
			continue;
		for (let k, v in r)
			if (ord(k) != 46 && !(k in [ "band", "node", "width", "channel", "channels", "path", "phy", "type" ]))
				cur.set("wireless", dev[".name"], k, v);
		// Keep the Wi-Fi generation the radio supports, change the width only.
		let mode = r.width ? htmode(dev, r.width, hw_width?.(dev)) : null;
		if (mode)
			cur.set("wireless", dev[".name"], "htmode", mode);
	}
	let choice = channel_choice(p, me, dev.band), ch = choice.channel;
	if (choice.allowed) {
		ch = p.channels[`${id}/${dev[".name"]}`];
		// Not planned yet: spread the nodes by their MAC.
		if (!(ch in choice.allowed))
			ch = choice.allowed[int(substr(id, -2), 16) % length(choice.allowed)];
	}
	if (ch)
		cur.set("wireless", dev[".name"], "channel", `${ch}`);
}

// 6 GHz knows neither open networks nor WPA2: open becomes OWE, PSK becomes SAE.
function encryption_6g(e) {
	return e == "none" ? "owe" : match(e, /^(psk|sae)/) ? "sae" : match(e, /^wpa[0-9]?(-mixed)?$/) ? "wpa3" : e;
}

// The digits of radio sections ("radio1" -> "1") name the Wi-Fi interfaces; where
// they are missing or not unique, the position of the radio is taken instead.
function radio_suffixes(devs) {
	let digits = map(devs, d => replace(d[".name"], /[^0-9]/g, ""));
	let unique = length(uniq(digits)) == length(digits) && !("" in digits);
	let out = {};
	for (let i, d in devs)
		out[d[".name"]] = unique ? digits[i] : `${i}`;
	return out;
}

// Returns the client interfaces: [ { ifname, network, isolate, allow_mac, allow_ip } ].
function render_wifi(p, me, interfaces, id, hw_width) {
	let clients = [], devs = sections("wireless", "wifi-device"), suffix = radio_suffixes(devs);
	for (let dev in devs) {
		render_radio(dev, p, me, id, hw_width);
		for (let w in p.wifis) {
			if (enabled(w.disabled) || !(dev.band in w.band) || !applies(w.node, me))
				continue;
			if (!interfaces[w.network]) {
				warn(`wifi '${w.name}' skipped, network '${w.network}' is not available`);
				continue;
			}
			let radio = suffix[dev[".name"]];
			let ifname = `${w.name}-${radio}`;

			// Unknown options (hidden, ieee80211r, ...) are passed on unchanged.
			let options = {};
			for (let k, v in w)
				if (ord(k) != 46 && !(k in [ "name", "band", "node", "allow_mac", "allow_ip", "isolate" ]))
					options[k] = v;
			if (dev.band == "6g")
				options.encryption = encryption_6g(w.encryption);
			let isolate = enabled(w.isolate);
			if (isolate)
				options.isolate = options.bridge_isolate = "1";
			push(clients, { ifname, network: w.network, isolate, allow_mac: w.allow_mac, allow_ip: w.allow_ip });
			add("wireless", "wifi-iface", `cl_${w.name}_${radio}`,
				{ ...options, device: dev[".name"], mode: "ap", ifname, network: interfaces[w.network] });
		}
	}
	return clients;
}

// Writes the complete translation through `cursor` (not yet committed).
// hw_width(wifi-device section) returns the widest channel the radio supports, if known.
function render(cursor, p, me, board, bridge, id, hw_width) {
	cur = cursor;
	warnings = [];
	clean(bridge);
	let interfaces = render_networks(p, me, board, bridge);
	let management = render_management(p, me, interfaces);
	let clients = render_wifi(p, me, interfaces, id, hw_width);
	return { interfaces, management, clients, warnings };
}

// Isolation across APs: an isolated client may only exchange frames with the
// gateway and explicitly allowed devices. Without a known MAC nothing passes.
// No client can pose as one of them, neither by IP (which also keeps the ARP
// lookup honest) nor by MAC. `macs(network, ip)` returns what is known about an IP,
// `gateways[network]` the MACs of its gateway.
// "meta protocol" is needed: "arp ..." alone does not match VLAN-tagged frames.
// The cluster protocol never goes out to Wi-Fi clients: they cannot use it, and
// multicast costs airtime at the lowest rate. Bridged mesh and WDS links have other
// interface names and still carry it.
function isolation_rules(clients, networks, gateways, macs) {
	let guard = "", forward = "", quiet = "";
	if (length(clients))
		quiet = `\t\toifname { ${join(", ", map(clients, c => `"${c.ifname}"`))} } meta protocol ip6 meta l4proto udp udp dport ${PORT} drop\n`;
	for (let c in clients) {
		let ips = c.isolate ? [ ...c.allow_ip ] : [], gw = networks[c.network]?.gateway_ip;
		if (gw)
			push(ips, gw);
		if (length(ips))
			guard += `\t\tiifname "${c.ifname}" meta protocol arp arp saddr ip { ${join(", ", uniq(ips))} } drop\n`;
		if (!c.isolate)
			continue;
		let ok = [ ...(gateways[c.network] ?? []), ...c.allow_mac ];
		for (let ip in c.allow_ip)
			push(ok, ...macs(c.network, ip));
		ok = uniq(ok);
		if (length(ok))
			forward += `\t\tiifname "${c.ifname}" ether saddr { ${join(", ", ok)} } drop\n`;
		forward += `\t\toifname "${c.ifname}" ${length(ok) ? `ether saddr != { ${join(", ", ok)} } ` : ""}drop\n`;
	}
	let chain = (hook, rules) => rules &&
		`\tchain ${hook} {\n\t\ttype filter hook ${hook} priority 0; policy accept;\n${rules}\t}\n`;
	let chains = chain("input", guard) + chain("forward", quiet + guard + forward) + chain("output", quiet);
	return "table bridge apcluster\ndelete table bridge apcluster\n" + (chains && `table bridge apcluster {\n${chains}}\n`);
}

export { render, isolation_rules, CONFIGS, WG_DIR, PORT };
