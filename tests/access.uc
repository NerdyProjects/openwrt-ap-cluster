// Unit test for shared logins. Usage: ucode tests/access.uc <work dir>
import { readfile, writefile, mkdir } from 'fs';
import { root_password, ssh_keys, HASH, KEY } from 'apcluster.access';
let ok = true, d = ARGV[0];
function check(name, cond, info) { printf("%s  %s%s\n", cond ? "ok   " : "FAIL ", name, info != null ? " " + sprintf("%J", info) : ""); ok = ok && cond; }
mkdir(d);

let shadow = `${d}/shadow`, hash = "$5$abc$0123456789abcdefABCDEF./";
writefile(shadow, "root::19000:0:99999:7:::\ndaemon:*:0:0:99999:7:::\n");
check("root gets the hash, other lines stay", root_password(shadow, hash) && readfile(shadow) == `root:${hash}:19000:0:99999:7:::\ndaemon:*:0:0:99999:7:::\n`, readfile(shadow));
check("nothing to do the second time", !root_password(shadow, hash));
check("a hash with a colon or line break is refused", !root_password(shadow, "$5$x:y") && !root_password(shadow, "$5$x\nevil::0") && index(readfile(shadow), "evil") < 0);

let keys = `${d}/authorized_keys`, managed = `${d}/managed`;
let own = "ssh-ed25519 AAAAown me@laptop", a = "ssh-ed25519 AAAAa admin-a", b = "ssh-rsa AAAAb admin-b";
writefile(keys, own + "\n");
check("profile keys are added, the user's own stays", ssh_keys(keys, managed, [ a, b ]) && readfile(keys) == `${own}\n${a}\n${b}\n`, readfile(keys));
check("removed from the profile: taken out", ssh_keys(keys, managed, [ b ]) && readfile(keys) == `${own}\n${b}\n`, readfile(keys));
check("a key that was there before is never ours", !ssh_keys(keys, managed, [ b, own ]) && ssh_keys(keys, managed, [ b ]) == false && index(readfile(keys), own) == 0, readfile(keys));
check("no keys in the profile: ours go, the user's stay", ssh_keys(keys, managed, []) && readfile(keys) == `${own}\n`, readfile(keys));

check("keys: plain lines only", match(a, KEY) && match(b, KEY) && !match('command="sh" ' + a, KEY) && !match(a + "\nssh-rsa AAAAx", KEY));
check("hashes: crypt format only", match(hash, HASH) && !match("secret", HASH) && !match("$6$a:b", HASH));
exit(ok ? 0 : 1);
