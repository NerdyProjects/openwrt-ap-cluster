// Announces a device that waits to be adopted into an AP cluster: every 10 s a
// plain packet to all nodes on lan, IPv6 link-local, so no address is needed.
// Cluster nodes list it in LuCI; one click there installs the cluster here.
// "open" tells that root has no password yet, so anyone on lan can log in.
'use strict';
import * as socket from 'socket';
import * as libubus from 'ubus';
import { readfile } from 'fs';

let sock = socket.create(socket.AF_INET6, socket.SOCK_DGRAM);
let model = json(readfile("/etc/board.json") ?? "{}").model?.name;
for (;;) {
	let dev = libubus.connect()?.call("network.interface.lan", "status")?.l3_device;
	let mac = trim(readfile("/sys/class/net/br-lan/address") ?? readfile(`/sys/class/net/${dev}/address`) ?? "");
	if (dev && mac)
		sock.send("APCN" + sprintf("%J", { mac, model, hostname: trim(readfile("/proc/sys/kernel/hostname")),
			open: !!match(readfile("/etc/shadow") ?? "", /(^|\n)root::/) }),
			0, { family: socket.AF_INET6, address: "ff02::1", port: 5387, interface: dev });
	sleep(10000);
}
