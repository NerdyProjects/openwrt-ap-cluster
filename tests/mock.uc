// Minimal netifd and hostapd objects for tests/cluster.sh. Node n serves client
// aa:bb:cc:00:00:0n and hears it probing, and the client of the next node too.
import * as uloop from 'uloop';
import * as libubus from 'ubus';
import { readfile } from 'fs';
uloop.init();
let ubus = libubus.connect();
let me = int(substr(trim(readfile("/sys/class/net/br-lan/address")), -1), 16);
let client = n => sprintf("aa:bb:cc:00:00:%02x", n);
ubus.publish("network.interface.lan", { status: { call: r => r.reply({ l3_device: "br-lan", "ipv4-address": [ { address: "10.0.0.1", mask: 8 } ] }) } });
ubus.publish("network.interface.cl_vpn", { status: { call: r => r.reply({ l3_device: "br-lan" }) } });
let ap = ubus.publish("hostapd.w_home-0", {
	get_status: { call: r => r.reply({ ssid: "Home", channel: 36, freq: 5180, airtime: { utilization: 51 } }) },
	get_clients: { call: r => r.reply({ freq: 5180, clients: { [client(me)]: { assoc: true, signal: -55, rate: { rx: 866700000, tx: 650000000 }, bytes: { rx: 1000 * time(), tx: 3000 * time() } } } }) }
});
function probe() {
	ap.notify("probe", { address: client(me % 3 + 1), signal: -60 - me, freq: 5180 });
	ap.notify("probe", { address: client(me), signal: -40, freq: 5180 });
	uloop.timer(2000, probe);
}
probe();
uloop.run();
