// Unit test for packet encryption. Usage: ucode tests/seal.uc
import { create } from 'apcluster.seal';
let a = create("0123456789abcdef0123456789abcdef"), b = create("fedcba9876543210fedcba9876543210");
let msg = { text: "naïve café \u0000 \n 'x'", n: -1, list: [ 1, 2 ] }, p = a.seal(msg), ok = true;
function check(name, cond) { printf("%s  %s\n", cond ? "ok   " : "FAIL ", name); ok = ok && cond; }
check("round trip", sprintf("%J", a.open(p)) == sprintf("%J", msg));
check("wrong key is rejected", b.open(p) == null);
check("plain text is not visible", index(p, "list") < 0);
check("same message never looks the same", a.seal(msg) != p);
let bad = 0;
for (let i = 0; i < length(p); i++)
	if (a.open(substr(p, 0, i) + chr(ord(p, i) ^ 1) + substr(p, i + 1)) != null)
		bad++;
check("every flipped byte is detected", bad == 0);
check("truncated packets are rejected", a.open(substr(p, 0, 40)) == null && a.open("") == null);
exit(ok ? 0 : 1);
