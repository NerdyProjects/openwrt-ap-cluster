// netifd and hostapd objects for tests/wifi.sh; the radio itself is real.
import * as uloop from 'uloop';
import * as libubus from 'ubus';
import { cursor } from 'uci';
import { access } from 'fs';
uloop.init();
let ubus = libubus.connect();
ubus.publish("network.interface.lan", { status: { call: r => r.reply({ l3_device: "br-lan" }) } });
ubus.publish("network.wireless", { status: { call: r => {
	let ch = cursor().get("wireless", "radio0", "channel");
	r.reply({ radio0: { up: access("/etc/apcluster/hostapd.pid"), config: { band: "2g", htmode: "HT20", channel: ch },
		interfaces: [ { ifname: "w_home-0", config: { mode: "ap" } } ] } });
} } });
uloop.run();
