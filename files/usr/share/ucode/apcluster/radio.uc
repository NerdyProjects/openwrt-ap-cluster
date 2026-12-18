// Radio measurements of this AP: airtime and, on request, who hears whom.
'use strict';

import * as nl80211 from 'nl80211';
import { readfile, glob, realpath } from 'fs';
import { weight } from 'apcluster.plan';

const NL = nl80211.const;
// A channel's load during a scan counts only if it was measured this long; a
// longer "visit" is a counter that has been running all along.
const MIN_SURVEY = 50, MAX_VISIT = 1000;	// ms
let counters = {};	// ifname -> last survey of the channel in use

// 6 GHz starts at 5925 MHz: its channel 2 lies at 5935, below channel 1 (5955).
function channel(freq) {
	return freq == 2484 ? 14
		: freq < 2484 ? (freq - 2407) / 5
		: freq == 5935 ? 2
		: freq < 5925 ? (freq - 5000) / 5
		: (freq - 5950) / 5;
}

function band(freq) {
	return freq < 2500 ? "2g" : freq < 5925 ? "5g" : "6g";
}

// Returns { frequency: counters in ms since the driver started }.
function survey(dev) {
	let out = {};
	for (let s in nl80211.request(NL.NL80211_CMD_GET_SURVEY, NL.NLM_F_DUMP, { dev }) || [])
		if (s.survey_info?.frequency)
			out[s.survey_info.frequency] = s.survey_info;
	return out;
}

function percent(part, total) {
	return total > 0 && part >= 0 ? min(100, int(part * 100 / total)) : null;
}

// Share of time since the last call in which the channel was busy for any reason,
// and in which this radio was transmitting itself.
function airtime(dev) {
	let use = filter(values(survey(dev)), s => s.in_use)[0], old = counters[dev];
	counters[dev] = use;
	if (!use || old?.frequency != use.frequency || !(use.time > old.time))
		return { freq: use?.frequency };
	// Not every driver counts busy or own transmit time: then it is unknown, not 0 %.
	let total = use.time - old.time, diff = k => type(use[k]) == "int" && type(old[k]) == "int" ? use[k] - old[k] : null;
	return { freq: use.frequency, busy: percent(diff("busy"), total), own: percent(diff("time_tx"), total) };
}

// All radios that currently run an access point.
function list(ubus) {
	let out = [];
	for (let name, r in ubus.call("network.wireless", "status")) {
		let aps = filter(r.interfaces ?? [], i => i.ifname && i.config?.mode == "ap");
		if (!r.up || !length(aps))
			continue;
		let air = airtime(aps[0].ifname);
		push(out, {
			name, ifname: aps[0].ifname, band: r.config.band,
			width: int(match(r.config.htmode, /[0-9]+$/)?.[0]) || 20,
			channel: air.freq ? channel(air.freq) : int(r.config.channel) || null,
			busy: air.busy, own: air.own,
			bssids: map(aps, i => trim(readfile(`/sys/class/net/${i.ifname}/address`) ?? ""))
		});
	}
	return out;
}

// Starts a passive scan in the background. It listens for about 110 ms per channel,
// long enough for a beacon; an active scan stays only 30 ms and misses neighbours.
function scan(ifname, frequencies) {
	let request = { dev: ifname, scan_flags: NL.NL80211_SCAN_FLAG_AP };
	if (length(frequencies))
		request.scan_frequencies = frequencies;
	// null is an error (busy, not supported), false an interrupted reply.
	let r = nl80211.request(NL.NL80211_CMD_TRIGGER_SCAN, 0, request);
	return r != null && r !== false;
}

// Wiphy information as a list. A dump filtered to one wiphy comes back as one
// merged object, an unfiltered one as an array.
function wiphy_info(filter) {
	let r = nl80211.request(NL.NL80211_CMD_GET_WIPHY, NL.NLM_F_DUMP, { ...filter, split_wiphy_dump: true });
	return type(r) == "array" ? r : type(r) == "object" ? [ r ] : [];
}

// The channels of the radio's own band, so a scan stays well below 10 s. On 6 GHz
// only every fourth 20 MHz channel can carry a discoverable network.
function frequencies(radio) {
	let out = [];
	for (let w in wiphy_info({ dev: radio.ifname }))
		for (let b in w?.wiphy_bands)	// the list has gaps for other chips
			for (let f in b?.freqs)
				if (f && !f.disabled && band(f.freq) == radio.band && (radio.band != "6g" || channel(f.freq) % 16 == 5))
					push(out, f.freq);
	return uniq(out);
}

// The phy of a wifi-device section: by option phy, or by option path, where
// "path+1" means the second phy on that device.
function find_phy(dev) {
	if (dev.phy)
		return dev.phy;
	let path = dev.path, n = 0, m = match(path ?? "", /^(.*)\+([0-9]+)$/);
	if (m) {
		path = m[1];
		n = int(m[2]);
	}
	if (!path)
		return null;
	let dir = "/sys/class/ieee80211/", found = [];
	for (let p in glob(dir + "*"))
		if (realpath(p + "/device") == "/sys/devices/" + path)
			push(found, { name: substr(p, length(dir)), index: int(readfile(p + "/index")) });
	sort(found, (a, b) => a.index - b.index);
	return found[n]?.name;
}

// The widest channel in MHz that a radio supports on its band, from the same
// capabilities wifi-scripts reads. null if unknown.
function hw_width(dev) {
	let phy = find_phy(dev), idx = { "2g": 0, "5g": 1, "6g": 3 }[dev.band];
	if (!phy || idx == null)
		return null;
	let wiphy = int(readfile(`/sys/class/ieee80211/${phy}/index`)), found = false;
	let ht = 0, vht = 0, he = 0, eht = 0;
	for (let w in wiphy_info({ wiphy })) {
		let b = (w?.wiphy == null || w.wiphy == wiphy) ? w?.wiphy_bands?.[idx] : null;
		if (!b)
			continue;
		found = true;
		ht |= b.ht_capa ?? 0;
		vht |= b.vht_capa ?? 0;
		for (let t in b.iftype_data)
			if (t?.iftypes?.ap) {
				he |= t.he_cap_phy?.[0] ?? 0;
				eht |= t.eht_cap_phy?.[0] ?? 0;
			}
	}
	if (!found)
		return null;
	if (idx == 0)	// HE PHY bit 1: 40 MHz in 2.4 GHz
		return (ht & 0x2) || (he & 0x2) ? 40 : 20;
	if (idx == 3 && (eht & 0x2))	// EHT PHY bit 1: 320 MHz in 6 GHz
		return 320;
	if ((vht & 0xc) || (he & 0x18))	// 160 MHz
		return 160;
	return vht || (he & 0x4) ? 80 : (ht & 0x2) ? 40 : 20;
}

// Calls back with the interface name whenever a scan has ended.
function on_scan_end(callback) {
	return nl80211.listener(e => callback(e.msg?.dev), [ NL.NL80211_CMD_NEW_SCAN_RESULTS, NL.NL80211_CMD_SCAN_ABORTED ]);
}

// What one scan pass measured on a channel, from its survey before and after.
// Drivers count in two ways: most add up, so the difference is the measurement;
// mt76 shows the last visit only (about 110 ms), so a new value is the
// measurement itself. Unchanged counters mean the channel was not visited.
function measured(prev, s) {
	let time = s.time - (prev?.time ?? 0), used = s.busy - (prev?.busy ?? 0);
	if (prev && time >= MIN_SURVEY && used >= 0 && used <= time)
		return { time, used };
	if (s.time >= MIN_SURVEY && s.time <= MAX_VISIT && s.busy >= 0 && s.busy <= s.time &&
	    (!prev || s.time != prev.time || s.busy != prev.busy))
		return { time: s.time, used: s.busy };
}

// Call after every scan pass, with radio.last set to the survey from before the
// first one: adds up what each channel of the band was measured with.
function scan_sample(radio) {
	let now = survey(radio.ifname);
	radio.load ??= {};
	for (let freq, s in now) {
		let m = band(int(freq)) == radio.band ? measured(radio.last?.[freq], s) : null;	// some chips scan all bands
		if (m) {
			let sum = (radio.load[freq] ??= { time: 0, used: 0 });
			sum.time += m.time;
			sum.used += m.used;
		}
	}
	radio.last = now;
}

// Where a foreign network sits and how wide it is, from its beacon: [ channel, MHz ].
// On 2.4 GHz the channel is the middle of a 40 MHz pair, elsewhere the primary one,
// as plan.uc puts 5 and 6 GHz channels into fixed blocks anyway.
//   HT Operation (61):  byte 1, bits 0-1 secondary channel above (1) or below (3), bit 2 40 MHz
//   VHT Operation (192): byte 0 width (1: 80 or 160, 2: 160), bytes 1 and 2 the centre segments
//   HE Operation (255, extension 36): the 6 GHz information, bits 0-1 of its control byte
function bss_width(b, band_name, ch) {
	let width = 20, at = ch;
	for (let ie in b.information_elements ?? []) {
		let d = ie?.data;
		if (type(d) != "string")
			continue;
		if (ie.type == 61 && length(d) >= 2 && (ord(d, 1) & 4) && (ord(d, 1) & 3) in [ 1, 3 ]) {
			width = max(width, 40);
			if (band_name == "2g")
				at = ch + ((ord(d, 1) & 3) == 1 ? 2 : -2);
		}
		else if (ie.type == 192 && band_name == "5g" && length(d) >= 3 && ord(d, 0) >= 1) {
			let s0 = ord(d, 1), s1 = ord(d, 2);
			width = max(width, ord(d, 0) == 2 || (s1 && (s1 - s0 == 8 || s0 - s1 == 8)) ? 160 : 80);
		}
		else if (ie.type == 255 && band_name == "6g" && length(d) >= 7 && ord(d, 0) == 36) {
			let params = ord(d, 1) | ord(d, 2) << 8 | ord(d, 3) << 16;
			let pos = 7 + (params & (1 << 14) ? 3 : 0) + (params & (1 << 15) ? 1 : 0);
			if ((params & (1 << 17)) && length(d) >= pos + 2)
				width = max(width, [ 20, 40, 80, 160 ][ord(d, pos + 1) & 3]);
		}
	}
	return [ at, width ];
}

// Condenses the scans of the last `age` ms and the samples of scan_sample().
// `owners` maps BSSIDs of the cluster to "node/radio".
//   heard     "node/radio" -> signal in dBm
//   foreign   "channel/MHz" -> summed weight of other networks (for the planning)
//   networks  channel -> [ number of other devices, strongest signal in dBm ]
//   busy      channel -> % busy while scanning, a sample of a fifth of a second
//   channels  the channels scanned
function scan_results(radio, owners, age) {
	let heard = {}, foreign = {}, networks = {}, busy = {}, seen = {};
	for (let r in nl80211.request(NL.NL80211_CMD_GET_SCAN, NL.NLM_F_DUMP, { dev: radio.ifname }) || []) {
		let b = r.bss, signal = int((b?.signal_mbm ?? -10000) / 100);
		if (!b?.bssid || b.seen_ms_ago > age || band(b.frequency) != radio.band)
			continue;
		let owner = owners[lc(b.bssid)], ch = channel(b.frequency);
		if (owner) {
			heard[owner] = max(heard[owner] ?? -100, signal);
			continue;
		}
		// Several SSIDs of one device differ in the first byte or last digit only.
		let device = `${ch}/${substr(lc(b.bssid), 3, 13)}`;
		if (seen[device])
			continue;
		seen[device] = true;
		let n = (networks[ch] ??= [ 0, signal ]);
		n[0]++;
		n[1] = max(n[1], signal);
		if (weight(signal)) {
			let key = join("/", bss_width(b, radio.band, ch));
			foreign[key] = (foreign[key] ?? 0) + weight(signal);
		}
	}
	for (let freq, sum in radio.load)
		busy[channel(int(freq))] = percent(sum.used, sum.time);
	return { heard, foreign, networks, busy, channels: map(radio.frequencies ?? [], channel) };
}

export { list, survey, frequencies, scan, on_scan_end, scan_sample, scan_results, hw_width, band };
