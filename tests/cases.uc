// Unit test for special cases of rendering and profile checks.
// Usage: ucode tests/cases.uc <work dir>
import { readfile, writefile, mkdir } from 'fs';
import { cursor } from 'uci';
import { load } from 'apcluster.profile';
import { render } from 'apcluster.render';

let ok = true, n = 0;
function check(name, cond, info) { printf("%s  %s%s\n", cond ? "ok   " : "FAIL ", name, info != null ? " " + sprintf("%J", info) : ""); ok = ok && cond; }

// Renders `profile` with the given UCI files on top of a fixture; returns { cur, p, r }.
function run(kind, files, profile, me, hw_width) {
	let dir = `${ARGV[0]}/${++n}`, fix = `tests/fixtures/${kind}/`;
	mkdir(ARGV[0]); mkdir(dir); mkdir(dir + "/delta");
	for (let c in [ "network", "wireless", "firewall", "dhcp" ])
		writefile(`${dir}/${c}`, files[c] ?? readfile(fix + c));
	writefile(dir + "/apcluster_profile", profile);
	let cur = cursor(dir, dir + "/delta"), p = load(cur);
	let r = length(p.errors) ? null : render(cur, p, me, json(readfile(fix + "board.json")), "br-lan", p.nodes[me]?.mac ?? "02:00:00:00:00:00", hw_width);
	return { cur, p, r };
}

let radios = `
config wifi-device 'radio0'
	option band '2g'
	option htmode 'HE20'
config wifi-device 'radio1'
	option band '5g'
	option htmode 'HT20'
config wifi-device 'radio2'
	option band '5g'
	option htmode 'VHT80'
config wifi-device 'radio3'
	option band '6g'
	option htmode 'EHT80'
`;
let wide = `
config wifi 'w_home'
	option ssid 'Home'
	option key 'secret-home'
	list band '2g'
	list band '5g'
	list band '6g'
config wifi 'w_open'
	option ssid 'Offen'
	option encryption 'none'
	list band '6g'
config radio
	option width '320'
`;
let t = run("dsa", { wireless: radios }, wide);
let mode = d => t.cur.get("wireless", d, "htmode");
check("2.4 GHz at most 40 MHz", mode("radio0") == "HE40", mode("radio0"));
check("802.11n at most 40 MHz", mode("radio1") == "HT40", mode("radio1"));
check("VHT at most 160 MHz", mode("radio2") == "VHT160", mode("radio2"));
check("320 MHz on 6 GHz with EHT", mode("radio3") == "EHT320", mode("radio3"));
check("6 GHz: PSK becomes SAE", t.cur.get("wireless", "cl_w_home_3", "encryption") == "sae", t.cur.get("wireless", "cl_w_home_3", "encryption"));
check("6 GHz: open becomes OWE", t.cur.get("wireless", "cl_w_open_3", "encryption") == "owe", t.cur.get("wireless", "cl_w_open_3", "encryption"));

t = run("dsa", { wireless: radios }, wide, null, d => d[".name"] == "radio2" ? 80 : null);
check("what the hardware reports is the limit", t.cur.get("wireless", "radio2", "htmode") == "VHT80", t.cur.get("wireless", "radio2", "htmode"));

t = run("dsa", {}, "config radio\n\toption width '100'\n");
check("an odd width is an error", length(t.p.errors) == 1, t.p.errors);

t = run("dsa", {}, "config cluster 'cluster'\n\toption root_password 'secret'\n\tlist ssh_key 'command=\"sh\" ssh-ed25519 AAAAx a'\n");
check("a password in clear and a key with options are refused", length(t.p.errors) == 2, t.p.errors);
t = run("dsa", {}, "config cluster 'cluster'\n\toption root_password '$5$salt$abcdefABCDEF0123./'\n\tlist ssh_key 'ssh-ed25519 AAAAx admin@laptop'\n");
check("a crypt hash and a plain key are fine", length(t.p.errors) == 0, t.p.errors);
t = run("dsa", {}, "config cluster 'cluster'\n\toption zonename 'Europe/Berlin'\nconfig node 'a'\n\toption mac '02:00:00:00:00:01'\n\toption hostname 'Cellar AP'\n");
check("a hostname with a blank and a zone without its string are refused", length(t.p.errors) == 2, t.p.errors);

let mesh = readfile("tests/fixtures/dsa/wireless") + `
config wifi-iface 'mesh_cellar'
	option device 'radio1'
	option mode 'mesh'
	option ifname 'mesh0'
	option network 'lan'
`;
t = run("dsa", { wireless: mesh }, `
config network 'guest'
	option vlan '20'
config node 'cellar'
	option mac '02:00:00:00:00:01'
	list trunk 'lan1'
	list trunk 'mesh0'
	list trunk 'mesh_garden'
	list trunk 'wlan9'
`, "cellar");
let ports = t.cur.get("network", "cl_VLAN20", "ports");
check("DSA: a mesh interface carries the VLANs", "mesh0:t" in ports && "lan1:t" in ports && !("lan2:t" in ports), ports);
check("DSA: mesh without ifname or unknown ports are reported", length(t.r.warnings) == 2 && !("mesh_garden:t" in ports), t.r.warnings);

let sw = readfile("tests/fixtures/swconfig/network") + `
config switch_vlan
	option device 'switch0'
	option vlan '3'
	option vid '20'
	option ports '0t 2t'
`;
t = run("swconfig", { network: sw }, `
config network 'guest'
	option vlan '20'
config network 'iot'
	option vlan '400'
`);
check("swconfig: an existing VLAN is left alone", !t.cur.get("network", "cl_VLAN20") && length(t.r.warnings) == 1, t.r.warnings);
check("swconfig: a free slot, the ID in vid", t.cur.get("network", "cl_VLAN400", "vlan") == "4" && t.cur.get("network", "cl_VLAN400", "vid") == "400",
	t.cur.get_all("network", "cl_VLAN400"));
// --- Review fixes ---
let errs = prof => run("dsa", {}, prof).p.errors;
check("a VLAN ID must be digits only", length(errs("config network 'x'\n\toption vlan '30x'\n")) == 1);
check("channels need a band, and must fit it", length(errs("config radio\n\tlist channels '1'\n")) == 1 &&
	length(errs("config radio\n\toption band '2g'\n\tlist channels '36'\n")) == 1 && length(errs("config radio\n\toption band '5g'\n\tlist channels '36'\n")) == 0);
let wifi = (enc, key) => `config wifi 'w'\n\toption ssid 'S'\n\toption encryption '${enc}'\n\toption key '${key}'\n`;
check("keys: printable, 8 to 63, or 64 hex digits, longer only for SAE",
	length(errs(wifi("psk2", "abc\tdefgh"))) == 1 && length(errs(wifi("psk2", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"))) == 0 &&
	length(errs(wifi("psk2", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"))) == 1 &&
	length(errs(wifi("sae", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"))) == 0);
check("an access port needs a network of the profile", length(errs("config node 'a'\n\toption mac '02:00:00:00:00:01'\n\tlist access 'lan3:guest'\n")) == 1);

t = run("dsa", {}, "config network 'vlan30'\n\toption vlan '30'\nconfig network 'vlan1'\n\toption vlan '40'\n");
check("network names cannot collide with generated sections",
	t.cur.get("network", "cl_VLAN30") == "bridge-vlan" && t.cur.get("network", "cl_VLAN1") == "bridge-vlan" && t.cur.get("network", "cl_vlan30") == "interface",
	[ t.cur.get("network", "cl_VLAN30"), t.cur.get("network", "cl_VLAN1"), t.cur.get("network", "cl_vlan30") ]);

let guest = readfile("tests/fixtures/dsa/network") + "\nconfig interface 'guest'\n\toption device 'br-lan.20'\n\toption proto 'static'\n";
t = run("dsa", { network: guest }, "config network 'iot'\n\toption vlan '30'\n");
check("the device's own br-lan.20 keeps a bridge-vlan once filtering is on", t.cur.get("network", "cl_VLAN20", "vlan") == "20" && t.cur.get("network", "guest", "device") == "br-lan.20",
	t.cur.get_all("network", "cl_VLAN20"));

t = run("dsa", {}, "config node 'gw'\n\toption mac '02:00:00:00:00:01'\nconfig network 'iot'\n\toption vlan '30'\n\toption gateway 'gw'\n\toption subnet '10.30.0.100/24'\n", "gw");
let start = int(t.cur.get("dhcp", "cl_iot", "start")), limit = int(t.cur.get("dhcp", "cl_iot", "limit"));
check("the DHCP pool leaves out the gateway's own address", !(100 >= start && 100 < start + limit), [ start, limit ]);

t = run("dsa", { wireless: "config wifi-device 'radio1'\n\toption band '2g'\n\toption htmode 'HE20'\nconfig wifi-device 'wifi1'\n\toption band '5g'\n\toption htmode 'HE80'\n" },
	"config wifi 'w_home'\n\toption ssid 'Home'\n\toption key 'secret-home'\n");
check("radios with the same number still get their own Wi-Fi interfaces", t.cur.get("wireless", "cl_w_home_0") && t.cur.get("wireless", "cl_w_home_1"),
	keys(t.cur.get_all("wireless")));
exit(ok ? 0 : 1);
