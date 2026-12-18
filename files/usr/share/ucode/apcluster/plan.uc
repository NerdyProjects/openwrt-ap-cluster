// Channel planning: pure calculation, no access to the system.
//
// A radio looks like this (see radio.uc for the measurements):
//   { key: "node/radio", band, width, channel, allowed: [ channels ] or null,
//     heard: { key: dBm }, foreign: { "channel/MHz": weight } }
// The load of other channels measured while scanning is not used: it is a sample
// of a fifth of a second, drivers count it differently, and it contains the
// cluster's own traffic, which `heard` covers already.
// Radios without `allowed` keep their channel, but are taken into account.
'use strict';

const STAY = 0.05;	// a change must be worth at least this much per radio

// How much a signal disturbs: 0 at -90 dBm, 1 from -50 dBm on.
function weight(signal) {
	return signal == null ? 0.0 : min(1.0, max(0.0, (signal + 90) / 40.0));
}

// Frequency range in MHz that a channel occupies at a given width.
function span(band, channel, width) {
	if (band == "2g") {
		let center = channel == 14 ? 2484 : 2407 + 5 * channel;
		return [ center - width / 2, center + width / 2 ];
	}
	let first = band == "6g" ? 1 : channel >= 149 ? 149 : channel >= 100 ? 100 : 36;
	let low = (band == "6g" ? 5950 : 5000) + 5 * first - 10;
	low += int((channel - first) * 5 / width) * width;
	return [ low, low + width ];
}

// A 40 MHz radio on 2.4 GHz lies above its channel up to 7, below it from 8 on,
// as wifi-scripts sets it up. Foreign networks come with their real middle.
function middle(band, channel, width) {
	return band == "2g" && width == 40 ? (channel <= 7 ? channel + 2 : channel - 2) : channel;
}

// Overlap of two channels: 0 none, 1 the narrower one lies within the other.
function overlap(band, a, width_a, b, width_b) {
	let x = span(band, a, width_a), y = span(band, b, width_b);
	return max(0, min(x[1], y[1]) - max(x[0], y[0])) * 1.0 / min(width_a, width_b);
}

function pair(a, b) {
	return a.band != b.band ? 0.0 : max(weight(a.heard?.[b.key]), weight(b.heard?.[a.key]));
}

// Cost of a channel caused by things the plan cannot change.
function outside(r, channel) {
	let cost = 0.0;
	// Foreign networks count with their own width; older nodes send a channel only.
	for (let key, w in r.foreign) {
		let f = split(key, "/");
		cost += w * overlap(r.band, middle(r.band, channel, r.width), r.width, int(f[0]), int(f[1] ?? 20));
	}
	// A change disconnects clients for a moment, so it must be worth something.
	if (channel != r.channel)
		cost += STAY;
	return cost;
}

// Costs of one radio on a channel, given what its neighbours use.
function cost(r, channel, channels) {
	let sum = outside(r, channel);
	for (let n in r.near)
		if (channels[n.key])
			sum += n.weight * overlap(r.band, middle(r.band, channel, r.width), r.width,
				middle(r.band, channels[n.key], n.width), n.width);
	return sum;
}

function total(radios, channels) {
	let sum = 0.0;	// every pair is seen from both sides, so count it half
	for (let r in radios)
		if (channels[r.key])
			sum += (cost(r, channels[r.key], channels) + outside(r, channels[r.key])) / 2;
	return sum;
}

// Gives one radio after another its best channel until nothing improves.
function improve(radios, channels) {
	for (let round = 0, changed = true; changed && round < 20; round++) {
		changed = false;
		for (let r in radios) {
			let best, best_cost;
			for (let ch in r.allowed) {
				let c = cost(r, ch, channels);
				if (best == null || c < best_cost - 0.0001) {
					best = ch;
					best_cost = c;
				}
			}
			if (best != null && channels[r.key] != best) {
				channels[r.key] = best;
				changed = true;
			}
		}
	}
	return channels;
}

// Returns { channels: { key: channel }, before, after } with the summed cost;
// valid is false if a radio currently uses a channel it must not use.
function plan(radios) {
	radios = map(radios, r => ({ ...r, near: [], load: 0.0 }));
	for (let a in radios)
		for (let b in radios) {
			let w = a.key == b.key ? 0 : pair(a, b);
			if (w) {
				push(a.near, { key: b.key, width: b.width, weight: w });
				a.load += w;
			}
		}
	// Those with the most neighbours choose first.
	sort(radios, (a, b) => a.load != b.load ? (a.load > b.load ? -1 : 1) : a.key < b.key ? -1 : 1);

	let current = {}, fixed = {}, valid = true;
	for (let r in radios) {
		current[r.key] = r.channel;
		if (!length(r.allowed))
			fixed[r.key] = r.channel;
		else if (!(r.channel in r.allowed))
			valid = false;
	}
	// Two attempts: from scratch and starting from what is in use.
	let a = improve(radios, { ...fixed }), b = improve(radios, { ...current });
	let cost_a = total(radios, a), cost_b = total(radios, b);
	return { channels: cost_a < cost_b ? a : b, before: total(radios, current), after: min(cost_a, cost_b), valid };
}

export { plan, overlap, weight };
