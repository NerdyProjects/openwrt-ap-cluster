// Records cluster packets and plays them back, for tests/cluster.sh.
//   ucode tests/replay.uc record <ifname> <seconds> <file>
//   ucode tests/replay.uc play <ifname> <file>
//   ucode tests/replay.uc announce <ifname> <json>   as a device waiting for adoption
import * as socket from 'socket';
import { readfile, writefile } from 'fs';

let mode = ARGV[0], dev = ARGV[1];
let s = socket.create(socket.AF_INET6, socket.SOCK_DGRAM);
s.setopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, true);
s.setopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, dev);
if (mode == "record") {
	s.bind({ family: socket.AF_INET6, address: "::", port: 5387 });
	let out = [], end = clock(true)[0] + int(ARGV[2]);
	while (clock(true)[0] < end)
		if (socket.poll(500, s)?.[0]?.[1]) {
			let p = s.recv(65535);
			if (p)
				push(out, hexenc(p));
		}
	writefile(ARGV[3], join("\n", out) + "\n");
}
else if (mode == "announce")
	s.send("APCN" + ARGV[2], 0, { family: socket.AF_INET6, address: "ff02::1", port: 5387, interface: dev });
else
	for (let h in split(trim(readfile(ARGV[2])), "\n"))
		s.send(hexdec(h), 0, { family: socket.AF_INET6, address: "ff02::1", port: 5387, interface: dev });
