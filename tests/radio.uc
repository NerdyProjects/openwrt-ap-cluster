// Unit test for airtime and scan evaluation with replayed driver answers.
// Usage: ucode -L 'tests/fake/*.uc' tests/radio.uc
import { list, survey, scan, scan_sample, scan_results } from 'apcluster.radio';
let ok = true;
function check(name, cond, info) { printf("%s  %s %J\n", cond ? "ok   " : "FAIL ", name, info); ok = ok && cond; }
let ubus = { call: () => ({ radio1: { up: true, config: { band: "5g", htmode: "VHT80", channel: "36" }, interfaces: [ { ifname: "x-1", config: { mode: "ap" } } ] },
	radio2: { up: true, config: {}, interfaces: [ { ifname: "m", config: { mode: "mesh" } } ] } }) };
let use = (time, busy, tx, frequency) => [ { survey_info: { frequency: 5200, time: 99, busy: 9 } }, { survey_info: { frequency: frequency ?? 5180, in_use: true, time, busy, time_tx: tx } } ];

global.survey = use(1000, 100, 50); let r = list(ubus);
check("first reading has no load yet, mesh is left out", length(r) == 1 && r[0].busy == null && r[0].channel == 36 && r[0].width == 80, r[0]);
global.survey = use(11000, 4100, 1050); r = list(ubus);
check("40 % busy, 10 % own", r[0].busy == 40 && r[0].own == 10, r[0]);
global.survey = use(500, 10, 1); r = list(ubus);
check("a counter reset gives no nonsense", r[0].busy == null, r[0]);
global.survey = use(9000, 100, 1, 5500); r = list(ubus);
check("neither does a channel change", r[0].busy == null && r[0].channel == 100, r[0]);
global.survey = [ { survey_info: { frequency: 2412, in_use: true, time: null } } ]; r = list(ubus);
check("drivers without counters are fine", r[0].busy == null && r[0].channel == 1, r[0]);
global.survey = []; r = list(ubus);
check("and those without survey", r[0].busy == null && r[0].channel == 36, r[0]);

// 2412 adds up (most drivers). 2442 and 2447 show the last visit only (mt76), each
// pass a new one of about 110 ms. 2422 is implausible, 2452 not visited at all,
// 2457 a counter that has been running for long and grew by 3 ms only.
let sv = (f, time, busy) => ({ survey_info: { frequency: f, time, busy } });
global.survey = [ sv(2412, 100, 100), sv(2422, 100, 50), sv(2442, 113, 3), sv(2447, 116, 1), sv(2452, 116, 9), sv(2457, 900000, 1000) ];
r[0].band = "2g"; r[0].last = survey("x"); r[0].load = {}; scan("x");
global.survey = [ sv(2412, 150, 115), sv(2422, 160, 300), sv(2442, 116, 3), sv(2447, 111, 19), sv(2452, 116, 9), sv(2457, 900003, 1003),
	sv(2437, 100, 5), sv(5180, 100, 5) ];
scan_sample(r[0]);
global.survey = [ sv(2412, 200, 130), sv(2422, 160, 300), sv(2442, 120, 106), sv(2447, 116, 91), sv(2452, 116, 9), sv(2457, 900003, 1003),
	sv(2437, 100, 5), sv(5180, 100, 5) ];
scan_sample(r[0]);
let bss = (bssid, frequency, dbm, seen_ms_ago) => ({ bss: { bssid, frequency, signal_mbm: dbm * 100, seen_ms_ago } });
global.scan = [ bss("02:00:00:00:00:01", 2412, -60, 100), bss("10:aa:bb:cc:dd:10", 2437, -50, 100), bss("12:aa:bb:cc:dd:11", 2437, -50, 100),
	bss("10:aa:bb:cc:ee:10", 2437, -95, 100), bss("10:aa:bb:cc:ff:10", 2462, -50, 60000) ];
let s = scan_results(r[0], { "02:00:00:00:00:01": "n1/radio0" }, 9000);
check("cluster nodes are recognised", s.heard["n1/radio0"] == -60, s.heard);
check("two SSIDs of one device count once, weak and old ones not at all", s.foreign["6/20"] == 1 && length(s.foreign) == 1, s.foreign);

// Widths from beacons, byte for byte as seen from real access points.
let ies = (...l) => ({ bss: { bssid: "20:00:00:00:00:01", frequency: l[0], signal_mbm: -5000, seen_ms_ago: 100, information_elements: slice(l, 1) } });
r[0].band = "5g"; r[0].load = {};
global.scan = [ ies(5500, { type: 61, data: chr(100, 5) }, { type: 192, data: chr(1, 106, 0) }) ];
check("5 GHz: HT40 above and VHT80 around 106 is 80 MHz", "100/80" in keys(scan_results(r[0], {}, 9000).foreign), scan_results(r[0], {}, 9000).foreign);
global.scan = [ ies(5260, { type: 61, data: chr(52, 5) }, { type: 192, data: chr(0, 54, 0) }) ];
check("5 GHz: VHT width 0 stays at 40 MHz", "52/40" in keys(scan_results(r[0], {}, 9000).foreign), scan_results(r[0], {}, 9000).foreign);
global.scan = [ ies(5180, { type: 61, data: chr(36, 5) }, { type: 192, data: chr(1, 42, 50) }) ];
check("5 GHz: VHT with segments 8 apart is 160 MHz", "36/160" in keys(scan_results(r[0], {}, 9000).foreign), scan_results(r[0], {}, 9000).foreign);
r[0].band = "2g";
global.scan = [ ies(2437, { type: 61, data: chr(6, 7) }) ];
check("2.4 GHz: HT40 below channel 6 sits around channel 4", "4/40" in keys(scan_results(r[0], {}, 9000).foreign), scan_results(r[0], {}, 9000).foreign);
global.scan = [ ies(2412, { type: 61, data: chr(1, 0) }), ies(2412, { type: 61 }) ];
check("2.4 GHz: plain HT and broken elements are 20 MHz", "1/20" in keys(scan_results(r[0], {}, 9000).foreign), scan_results(r[0], {}, 9000).foreign);
check("per channel: number of other devices and the strongest, weak ones included", s.networks["6"][0] == 2 && s.networks["6"][1] == -50 && length(s.networks) == 1, s.networks);
check("load from adding counters covers the scan only", s.busy["1"] == 30, s.busy);
check("last-visit counters (mt76) count each visit, over both passes", s.busy["7"] == 46 && s.busy["8"] == 48, s.busy);
check("implausible, unvisited and long-running counters are left out", !("3" in keys(s.busy)) && !("9" in keys(s.busy)) && !("10" in keys(s.busy)), s.busy);
check("first readings without a before count, other bands not", s.busy["6"] == 5 && length(s.busy) == 4, s.busy);
exit(ok ? 0 : 1);
