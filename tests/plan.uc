// Unit test for channel planning. Usage: ucode tests/plan.uc
import { plan, overlap } from 'apcluster.plan';
let ok = true;
function check(name, cond, info) { printf("%s  %s%s\n", cond ? "ok   " : "FAIL ", name, info ? " " + sprintf("%J", info) : ""); ok = ok && cond; }
function radio(key, band, width, channel, allowed, heard, more) { return { key, band, width, channel, allowed, heard, foreign: {}, busy: {}, ...(more ?? {}) }; }

check("2.4 GHz: 1 and 6 do not overlap, 1 and 3 half", overlap("2g", 1, 20, 6, 20) == 0 && overlap("2g", 1, 20, 3, 20) == 0.5);
check("5 GHz: 36 and 48 share an 80 MHz block, 36 and 52 do not", overlap("5g", 36, 80, 48, 80) == 1 && overlap("5g", 36, 80, 52, 80) == 0);
check("5 GHz: but they do at 160 MHz", overlap("5g", 36, 160, 52, 80) == 1);
check("5 GHz: 100-112, 116-128 and 149-161 are separate", overlap("5g", 100, 80, 116, 80) == 0 && overlap("5g", 144, 80, 149, 80) == 0);
check("6 GHz: 1 and 13 share a block, 1 and 17 do not", overlap("6g", 1, 80, 13, 80) == 1 && overlap("6g", 1, 80, 17, 80) == 0);

let all = [ 1, 6, 11 ];
let r = plan([ radio("a", "2g", 20, 1, all, { b: -50, c: -55 }), radio("b", "2g", 20, 1, all, { a: -50, c: -50 }), radio("c", "2g", 20, 1, all, { a: -55, b: -50 }) ]);
check("three APs in range get three channels", length(uniq(values(r.channels))) == 3 && r.after < r.before, r.channels);

// a - b - c - d in a row: neighbours must differ, distant ones may share
r = plan([ radio("a", "5g", 80, 36, [ 36, 52 ], { b: -60 }), radio("b", "5g", 80, 36, [ 36, 52 ], { a: -60, c: -60 }),
	radio("c", "5g", 80, 36, [ 36, 52 ], { b: -60, d: -60 }), radio("d", "5g", 80, 36, [ 36, 52 ], { c: -60 }) ]);
check("a row of four needs only two channels", r.channels.a != r.channels.b && r.channels.b != r.channels.c && r.channels.c != r.channels.d, r.channels);

r = plan([ radio("a", "2g", 20, 1, [ 1, 6 ], { b: -50 }), radio("b", "2g", 20, 1, [ 1, 6 ], { a: -50 }), radio("c", "2g", 20, 1, [ 1, 6 ], { a: -80, b: -60 }) ]);
check("too few channels: the weakest pair shares", r.channels.a == r.channels.c && r.channels.a != r.channels.b, r.channels);

r = plan([ radio("a", "2g", 20, 1, all, {}, { foreign: { "1": 2.5, "6": 0.8 } }) ]);
check("foreign networks are avoided", r.channels.a == 11, r.channels);
r = plan([ radio("a", "2g", 20, 1, [ 6, 11 ], {}, { busy: { "6": 0, "11": 90 }, foreign: { "6": 0.6 } }) ]);
check("foreign networks count, the scan's load does not; forbidden channels are never used", r.channels.a == 11 && !r.valid, r.channels);
r = plan([ radio("a", "5g", 20, 108, [ 36, 108 ], {}, { foreign: { "100/80": 1.0 } }) ]);
check("a foreign 80 MHz network on 100 also covers 108", r.channels.a == 36, r.channels);
r = plan([ radio("a", "5g", 20, 108, [ 36, 108 ], {}, { foreign: { "100": 1.0 } }) ]);
check("an older node's channel without width counts as 20 MHz", r.channels.a == 108, r.channels);
r = plan([ radio("a", "2g", 20, 6, all, { b: -50 }), radio("b", "2g", 20, 6, null, { a: -50 }) ]);
check("a fixed radio stays, the other one gives way", r.channels.b == 6 && r.channels.a != 6, r.channels);
r = plan([ radio("a", "2g", 20, 11, all, {}), radio("b", "5g", 80, 36, [ 36, 52 ], { a: -40 }) ]);
check("nothing changes without a reason, bands are independent", r.channels.a == 11 && r.channels.b == 36, r.channels);
r = plan([ radio("a", "2g", 20, 1, all, {}), radio("b", "2g", 20, 1, all, { a: -60 }) ]);
check("being heard in one direction is enough", r.channels.a != r.channels.b, r.channels);

// 40 radios: must stay fast enough for a small router
let many = [];
for (let i = 0; i < 40; i++) { let h = {}; for (let j = 0; j < 40; j++) if (j != i) h["r" + j] = -50 - 2 * (i > j ? i - j : j - i); push(many, radio("r" + i, "5g", 80, 36, [ 36, 52, 100, 116 ], h)); }
let t = clock(true); r = plan(many); let u = clock(true);
check(`40 radios in ${int((u[0] - t[0]) * 1000 + (u[1] - t[1]) / 1000000)} ms`, r.after < r.before / 3, [ r.before, r.after ]);
exit(ok ? 0 : 1);
