// Shared logins from the profile: root's password hash and SSH keys for root.
// Only what the profile names is touched; everything else in the files stays.
'use strict';

import { readfile, writefile, rename, chmod, unlink } from 'fs';

// A crypt(3) hash: what goes into /etc/shadow, so no ":" and no line break.
const HASH = /^\$[0-9a-z]+\$[^:[:space:]]+$/;
// A plain public key line, without options such as command="...".
const KEY = /^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com) [A-Za-z0-9+\/]+=*( [ -~]*)?$/;

// Replaces a file in one step; where that is impossible (a file mounted onto its
// place, as in tests/cluster.sh) it is written over directly.
function put(path, text) {
	let tmp = path + ".apcluster";
	if (writefile(tmp, text) != null && chmod(tmp, 0600) && rename(tmp, path))
		return true;
	unlink(tmp);
	return writefile(path, text) != null;
}

// Sets root's password hash in `shadow`. Returns true if it changed.
function root_password(shadow, hash) {
	let text = readfile(shadow);
	if (text == null || !match(hash, HASH))
		return false;
	let lines = split(text, "\n"), changed = false;
	for (let i, l in lines) {
		let f = split(l, ":");
		if (f[0] == "root" && length(f) > 1 && f[1] != hash) {
			f[1] = hash;
			lines[i] = join(":", f);
			changed = true;
		}
	}
	return changed && put(shadow, join("\n", lines));
}

// Puts the profile's `keys` into `file`. Keys that apcluster added before and that
// the profile no longer has are taken out; `managed` remembers which are ours. A
// key that was there before apcluster is never ours, so it is never taken out.
// Returns true if `file` changed.
function ssh_keys(file, managed, keys) {
	let before = readfile(file) ?? "", lines = filter(split(before, "\n"), l => length(l));
	let ours = filter(split(readfile(managed) ?? "", "\n"), l => length(l)), want = {};
	for (let k in keys)
		want[k] = true;
	let out = filter(lines, l => !(l in ours) || want[l]);
	let now_ours = filter(keys, k => k in ours || !(k in lines));
	for (let k in keys)
		if (!(k in out))
			push(out, k);
	let text = length(out) ? join("\n", out) + "\n" : "";
	let mine = length(now_ours) ? join("\n", now_ours) + "\n" : "";
	if (mine != (readfile(managed) ?? ""))
		put(managed, mine);
	return text != before && put(file, text);
}

export { root_password, ssh_keys, HASH, KEY };
