// Plain ARP for networks where this device may have no address itself.
'use strict';

import * as socket from 'socket';
import { readfile } from 'fs';

const ETH_P_ARP = 0x0806, WAIT = 200;	// ms

function open(dev) {
	let mac = replace(trim(readfile(`/sys/class/net/${dev}/address`) ?? ""), /:/g, "");
	let sock = socket.create(socket.AF_PACKET, socket.SOCK_RAW | socket.SOCK_NONBLOCK);
	// bind() insists on an address, although the kernel ignores it here.
	let local = { family: socket.AF_PACKET, protocol: ETH_P_ARP, interface: dev, address: "00:00:00:00:00:00" };
	if (length(mac) == 12 && sock?.bind(local))
		return { sock, mac };
	sock?.close();
	return null;
}

function hex(ip) {
	return join("", map(iptoarr(ip), b => sprintf("%02x", b)));
}

// Broadcasts an ARP request; all arguments are hex strings.
function request(port, sender, target) {
	port.sock.send(hexdec("ffffffffffff" + port.mac + "0806" + "0001080006040001" +
		port.mac + sender + "000000000000" + target));
}

// Finds the MACs behind IPv4 addresses with probes that carry no sender address
// (RFC 5227). Returns { ip: [ mac, ... ] } for those that answered. With CARP or
// VRRP the frame's sender can differ from the announced address; both count.
function probe(dev, ips) {
	let port = open(dev), found = {}, wanted = {};
	if (!port)
		return found;
	for (let ip in ips) {
		wanted[hex(ip)] = ip;
		request(port, "00000000", hex(ip));
	}
	let left = WAIT, start = clock(true);
	while (left > 0 && length(found) < length(wanted) && socket.poll(left, port.sock)?.[0]?.[1]) {
		for (let frame; (frame = port.sock.recv(128));) {
			let f = hexenc(frame), ip = wanted[substr(f, 56, 8)];
			if (!ip || substr(f, 40, 4) != "0002")	// not a reply we asked for
				continue;
			found[ip] = uniq(map([ substr(f, 12, 12), substr(f, 44, 12) ],
				m => join(":", map(match(m, /../g), x => x[0]))));
		}
		let t = clock(true);
		left = WAIT - (t[0] - start[0]) * 1000 - int((t[1] - start[1]) / 1000000);
	}
	port.sock.close();
	return found;
}

// Gratuitous ARP: tells everyone that `ip` has moved to this device.
function announce(dev, ip) {
	let port = open(dev);
	if (port)
		request(port, hex(ip), hex(ip));
	port?.sock.close();
}

export { probe, announce };
