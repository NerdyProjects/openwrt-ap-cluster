// Unit test for client statistics with a stand-in for hostapd. Usage: ucode tests/stats.uc
import { wifi } from 'apcluster.stats';
let ok = true;
function check(name, cond, info) { printf("%s  %s %J\n", cond ? "ok   " : "FAIL ", name, info); ok = ok && cond; }

let clients = {};
let ubus = {
	list: () => [ "hostapd.w_home-1", "network.wireless" ],
	call: (obj, method) => method == "get_status" ? { ssid: "Home", channel: 36, freq: 5180 } : { clients }
};
let client = (rx, tx) => ({ assoc: true, signal: -50, rate: { rx: 57350000, tx: 6500000 }, bytes: { rx, tx } });

clients = { "aa:bb:cc:00:00:01": client(1000, 5000) };
let c = wifi(ubus)[0].clients[0];
check("link rates in bit/s, totals in bytes, no throughput yet", c.rx == 57350000 && c.rx_bytes == 1000 && c.rx_bps == null, c);

sleep(1000);
clients = { "aa:bb:cc:00:00:01": client(1000 + 125000, 5000 + 250000) };
c = wifi(ubus)[0].clients[0];
check("throughput from the counters: 1 and 2 Mbit/s", c.rx_bps > 950000 && c.rx_bps < 1050000 && c.tx_bps > 1900000 && c.tx_bps < 2100000, c);

clients = { "aa:bb:cc:00:00:01": client(10, 20) };
c = wifi(ubus)[0].clients[0];
check("reconnected client: counters start again, no nonsense", c.rx_bps == null && c.tx_bps == null, c);

clients = {};
wifi(ubus);
clients = { "aa:bb:cc:00:00:01": client(500000, 500000) };
c = wifi(ubus)[0].clients[0];
check("a client that was gone starts without throughput", c.rx_bps == null, c);
exit(ok ? 0 : 1);
