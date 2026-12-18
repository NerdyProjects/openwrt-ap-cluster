// Renders tests/fixtures/profile for one device and prints the resulting UCI.
// Usage: ucode tests/render.uc <dsa|swconfig> <node name> <work dir>
import { readfile, writefile, mkdir } from 'fs';
import { cursor } from 'uci';
import { load } from 'apcluster.profile';
import { render, isolation_rules, CONFIGS } from 'apcluster.render';

let kind = ARGV[0], me = ARGV[1], dir = ARGV[2], fix = `tests/fixtures/${kind}/`;
mkdir(dir); mkdir(dir + "/delta");
for (let c in CONFIGS)
	if (!readfile(`${dir}/${c}`))
		writefile(`${dir}/${c}`, readfile(fix + c));
writefile(dir + "/apcluster_profile", readfile(`${dir}/profile.in`) ?? readfile("tests/fixtures/profile"));
let cur = cursor(dir, dir + "/delta"), p = load(cur);
let r = render(cur, p, me, json(readfile(fix + "board.json")), "br-lan", p.nodes[me]?.mac ?? "02:00:00:00:00:00");
for (let c in CONFIGS)
	cur.commit(c);
let macs = {};
for (let name, n in p.networks)
	macs[name] = n.gateway_mac;
writefile(dir + "/isolation.nft", isolation_rules(r.clients, p.networks, macs, () => []));
printf("errors %J\nwarnings %J\ninterfaces %J\n", p.errors, r.warnings, r.interfaces);
