// Authenticated encryption for cluster packets, built on HMAC-SHA256 only
// (OpenWrt ships no AES binding for ucode). Encrypt-then-MAC:
//   packet = "APC1" | nonce(16) | JSON xor HMAC(Ke, nonce|counter) | HMAC(Km, everything before)
'use strict';

import { sha256 } from 'digest';
import { pack, unpack } from 'struct';
import { open } from 'fs';

const MAGIC = "APC1", NONCE = 16, TAG = 32, BLOCK = 64, CHUNK = 1024;

// XORs 32-bit words; far faster in ucode than going byte by byte.
function xor(a, b) {
	let n = length(a), words = int((n + 3) / 4);
	let x = unpack(`!${words}I`, a + substr("\0\0\0", 0, words * 4 - n));
	let y = unpack(`!${words}I`, b);
	for (let i = 0; i < words; i++)
		x[i] ^= y[i];
	return substr(pack(`!${words}I`, ...x), 0, n);
}

// Precompute the padded HMAC keys once; key must be at most 64 bytes.
function hmac_key(key) {
	let inner = "", outer = "";
	for (let i = 0; i < BLOCK; i++) {
		let k = i < length(key) ? ord(key, i) : 0;
		inner += chr(k ^ 0x36);
		outer += chr(k ^ 0x5c);
	}
	return { inner, outer };
}

function hmac(k, msg) {
	return hexdec(sha256(k.outer + hexdec(sha256(k.inner + msg))));
}

function keystream_xor(k, nonce, data) {
	let out = "", n = 0;
	for (let pos = 0; pos < length(data); pos += CHUNK) {
		let part = substr(data, pos, CHUNK), stream = "";
		while (length(stream) < length(part))
			stream += hmac(k, nonce + sprintf("%08x", n++));
		out += xor(part, stream);
	}
	return out;
}

function random(n) {
	let fd = open("/dev/urandom", "r");
	let data = fd?.read(n);
	fd?.close();
	if (length(data) != n)
		die("no random data");
	return data;
}

// Returns { seal(obj) -> packet, open(packet) -> obj | null } for a shared secret.
function create(secret) {
	let master = hmac_key(hexdec(sha256(secret)));
	let ke = hmac_key(hmac(master, "encrypt"));
	let km = hmac_key(hmac(master, "authenticate"));

	return {
		seal: function(obj) {
			let nonce = random(NONCE);
			let head = MAGIC + nonce + keystream_xor(ke, nonce, sprintf("%J", obj));
			return head + hmac(km, head);
		},
		open: function(packet) {
			let end = length(packet) - TAG;
			if (end <= length(MAGIC) + NONCE || substr(packet, 0, length(MAGIC)) != MAGIC)
				return null;
			if (hmac(km, substr(packet, 0, end)) != substr(packet, end))
				return null;
			let start = length(MAGIC) + NONCE;
			try {
				return json(keystream_xor(ke, substr(packet, length(MAGIC), NONCE),
					substr(packet, start, end - start)));
			}
			catch (e) {
				return null;
			}
		}
	};
}

export { create };
