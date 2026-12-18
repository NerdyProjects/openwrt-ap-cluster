#!/bin/sh
# Prepares the cluster for OpenWrt devices. Creates in <out>:
#   files/          overlay for the Image Builder (make image FILES=...)
#   firstboot.sh    for the Firmware Selector, "Script to run on first boot": a
#                   plain AP that waits to be adopted by this cluster, reachable
#                   with your SSH key only. Contains no secrets.
#   firstboot-generic.sh  the same for any cluster, without keys: open (no root
#                   password) until it is adopted
#   install.sh      installs on a running device over SSH: install.sh [-a] root@<address>
#   bundle.tar.gz   what install.sh sends; contains the cluster key
set -e

usage() {
	cat >&2 <<-EOF
	Usage: $0 [-a] [-l] [-k keyfile] [-p profile] [-w name.conf] [-s key.pub] [-o out]
	  -a  Image Builder: plain access point, lan becomes DHCP client, no DHCP server
	  -l  leave out the LuCI pages (any other node shows the status too)
	  -k  cluster key, created if missing (default: cluster.key); the adoption key
	      <keyfile>.adopt is created next to it
	  -p  cluster profile to build in (see profile.example)
	  -w  WireGuard file for a gateway, can be repeated
	  -s  your SSH public key for new devices
	      (default: ~/.ssh/id_ed25519.pub, id_ecdsa.pub or id_rsa.pub)
	  -o  output directory (default: out)
	EOF
	exit 1
}

src=$(cd "$(dirname "$0")" && pwd)
ap=0 luci=1 keyfile=cluster.key profile= wg= sshkey= out=out
while getopts alk:p:w:s:o: opt; do
	case $opt in
	a) ap=1 ;;
	l) luci=0 ;;
	k) keyfile=$OPTARG ;;
	p) profile=$OPTARG ;;
	w) wg="$wg $OPTARG" ;;
	s) sshkey=$OPTARG ;;
	o) out=$OPTARG ;;
	*) usage ;;
	esac
done
[ -n "$sshkey" ] || for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_rsa.pub; do
	[ -s "$f" ] && { sshkey=$f; break; }
done
# Public keys only, one per line: they end up on devices and, with firstboot.sh,
# on the Firmware Selector's build server.
public_keys() {
	grep -q . "$1" 2>/dev/null && ! grep -q 'PRIVATE KEY' "$1" &&
		! grep -v '^[[:space:]]*$' "$1" | grep -qvE \
		'^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com) [A-Za-z0-9+/]+=*( .*)?$'
}
if [ -n "$sshkey" ] && ! public_keys "$sshkey"; then
	echo "$sshkey: not an SSH public key. Give the .pub file, e.g. -s ~/.ssh/id_ed25519.pub" >&2
	exit 1
fi

umask 077
[ -s "$keyfile" ] || {
	head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$keyfile"
	echo "created $keyfile - keep it, every node needs the same key" >&2
}
key=$(tr -cd 'A-Za-z0-9' < "$keyfile")
[ ${#key} -ge 32 ] || { echo "$keyfile: key needs at least 32 letters or digits" >&2; exit 1; }

# The adoption key: cluster nodes log in with it to install the cluster on a
# new device, which trusts its public half from the first boot on.
adopt=$keyfile.adopt
[ -s "$adopt" ] && [ -s "$adopt.pub" ] || {
	rm -f "$adopt" "$adopt.pub"
	ssh-keygen -q -t ed25519 -N '' -C apcluster-adopt -f "$adopt"
	echo "created $adopt - keep it with $keyfile" >&2
}
# dbclient reads its own key format only. For ed25519 that holds the same 64
# bytes (seed and public key) as OpenSSH's, which are at a fixed place there.
ssh-keygen -y -P '' -f "$adopt" >/dev/null 2>&1 || { echo "$adopt: must be an ed25519 key without passphrase" >&2; exit 1; }
dropbear_key() {
	printf '\000\000\000\013ssh-ed25519\000\000\000\100'
	sed '1d;$d' "$adopt" | tr -d '\n' | base64 -d | dd bs=1 skip=161 count=64 2>/dev/null
}
[ "$(dropbear_key | wc -c)" -eq 83 ] || { echo "$adopt: cannot convert for dropbear" >&2; exit 1; }

# --- Overlay for the Image Builder ---
files=$out/files
mkdir -p "$out"
[ "$(cd "$out" && pwd)" != "$src" ] || { echo "-o must not be the source directory" >&2; exit 1; }
rm -rf "$files" "$out/first-boot.sh"
mkdir -p "$out"
cp -R "$src/files" "$files"
[ $luci = 1 ] || rm -rf "$files/www" "$files/usr/share/luci" "$files/usr/share/rpcd"
cat > "$files/etc/config/apcluster" <<EOF
config node 'main'
	option enabled '1'
	option ap_mode '$ap'
	option key '$key'
EOF
[ -z "$profile" ] || cat "$profile" > "$files/etc/config/apcluster_profile"
mkdir -p "$files/etc/apcluster"
dropbear_key > "$files/etc/apcluster/adopt.key"
# Who may log in on nodes adopted later: your keys and the adoption key.
{ [ -z "$sshkey" ] || cat "$sshkey"; echo; cat "$adopt.pub"; } | grep . > "$files/etc/apcluster/authorized_keys"
for f in $wg; do
	mkdir -p "$files/etc/apcluster/wg"
	cp "$f" "$files/etc/apcluster/wg/"
done
# Your keys and the adoption key: without the latter, rollouts cannot log in.
mkdir -p "$files/etc/dropbear"
cat "$files/etc/apcluster/authorized_keys" > "$files/etc/dropbear/authorized_keys"
find "$files" -type d -exec chmod 755 {} +
find "$files" -type f -exec chmod 644 {} +
chmod 755 "$files/etc/init.d/apcluster" "$files/etc/uci-defaults/"* "$files/usr/sbin/apclusterd" \
	"$files/usr/libexec/apcluster/"*
chmod 700 "$files/etc/apcluster"
chmod 600 "$files/etc/config/"* "$files/etc/apcluster/adopt.key" "$files/etc/apcluster/authorized_keys"
[ -z "$wg" ] || chmod 600 "$files/etc/apcluster/wg/"*
chmod 600 "$files/etc/dropbear/authorized_keys"

# --- Bundle for install.sh: the overlay without what belongs to the image ---
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -Rp "$files/." "$stage"
rm -rf "$stage/etc/config" "$stage/etc/uci-defaults/90-apcluster" "$stage/etc/dropbear" "$stage/lib/upgrade"
printf "config node 'main'\n\toption enabled '1'\n\toption ap_mode '0'\n\toption key '%s'\n" "$key" \
	> "$stage/etc/apcluster/new-config"
[ -z "$profile" ] || cat "$profile" > "$stage/etc/apcluster/new-profile"
(cd "$stage" && find usr www etc/init.d etc/uci-defaults -type f 2>/dev/null | sed 's|^|/|') > "$stage/etc/apcluster/new-manifest"
# Files only: directory entries would change the modes of / and /etc.
(cd "$stage" && find . -type f | sort | tar --owner=0 --group=0 -czf - -T -) > "$out/bundle.tar.gz"

cat > "$out/install.sh" <<'EOF'
#!/bin/sh
# Installs or updates the AP cluster on a running OpenWrt device over SSH, with
# the bundle.tar.gz next to this script. Usage: install.sh [-a] [-i key] root@<address>
#   -a  make it a plain access point: lan becomes DHCP client, no DHCP server
#   -i  private SSH key to log in with
# Link-local works without any IPv4: root@fe80::1%eth0 (ping ff02::1%eth0 lists them).
# A node keeps its cluster key and profile; only the program is replaced.
set -e
a= key=
while getopts ai: opt; do
	case $opt in
	a) a=-a ;;
	i) key="-i $OPTARG" ;;
	*) exit 1 ;;
	esac
done
shift $((OPTIND - 1))
[ -n "$1" ] || { sed -n '2,7s/^# //p' "$0" >&2; exit 1; }
ssh $key -o StrictHostKeyChecking=accept-new "$1" "tar -xzf - -C / && /usr/libexec/apcluster/setup $a" \
	< "$(dirname "$0")/bundle.tar.gz"
echo "installed on ${1#*@}" >&2
EOF
chmod 755 "$out/install.sh"

# --- Scripts for the Firmware Selector ---

# The part both have: plain AP, and the announcer until a cluster adopts it.
firstboot_common() {
	sed -n '/^mac=/,$p' "$src/files/usr/libexec/apcluster/ap-mode"
	echo "mkdir -p /usr/share/apcluster-announce"
	echo "cat > /usr/share/apcluster-announce/announce.uc <<'UC'"
	cat "$src/firstboot/announce.uc"
	echo "UC"
	echo "cat > /etc/init.d/apcluster-announce <<'INIT'"
	cat "$src/firstboot/announce.init"
	echo "INIT"
	echo "chmod 755 /etc/init.d/apcluster-announce"
	echo "/etc/init.d/apcluster-announce enable"
	# The boot has listed its services before this script runs: start it now.
	echo "/etc/init.d/apcluster-announce start"
	echo "exit 0"
}

# check <file>: nothing secret may get to the build server.
check() {
	if grep -q 'PRIVATE KEY' "$1"; then
		rm -f "$1"
		echo "${1##*/} would contain a private key, removed" >&2
		exit 1
	fi
	size=$(wc -c < "$1")
	[ "$size" -le 20480 ] || echo "warning: ${1##*/} has $size bytes, the Firmware Selector takes 20480" >&2
}

{
	cat <<'EOF'
# apcluster: makes this device a plain access point that announces itself on
# lan until any AP cluster adopts it (LuCI: Network > AP Cluster). Holds no keys:
# until then root has no password and anyone on lan can log in, so adopt soon.
# Does nothing on a cluster node: this runs again after every sysupgrade.
[ -n "$(uci -q get apcluster.main.key)" ] && exit 0
EOF
	firstboot_common
} > "$out/firstboot-generic.sh"
check "$out/firstboot-generic.sh"

if [ -z "$sshkey" ]; then
	rm -f "$out/firstboot.sh"
	echo "no SSH public key (-s), so no firstboot.sh: it turns password login off" >&2
else
	{
		cat <<'EOF'
# apcluster: makes this device a plain access point that announces itself on
# lan until a node of this cluster adopts it (LuCI: Network > AP Cluster). Holds
# public keys only. Root gets a random password: log in with your SSH key.
# Does nothing on a cluster node: this runs again after every sysupgrade.
[ -n "$(uci -q get apcluster.main.key)" ] && exit 0
mkdir -p /etc/dropbear
cat >> /etc/dropbear/authorized_keys <<'KEYS'
EOF
		cat "$files/etc/apcluster/authorized_keys"
		cat <<'EOF'
KEYS
chmod 600 /etc/dropbear/authorized_keys
uci -q batch <<'UCI'
set dropbear.@dropbear[0].PasswordAuth='off'
set dropbear.@dropbear[0].RootPasswordAuth='off'
commit dropbear
UCI
pw=$(tr -dc A-Za-z0-9 </dev/urandom | head -c 24)
printf '%s\n%s\n' "$pw" "$pw" | passwd root >/dev/null 2>&1
EOF
		firstboot_common
	} > "$out/firstboot.sh"
	check "$out/firstboot.sh"
fi

echo "ready in $out:" $(cd "$out" && ls -d files install.sh firstboot*.sh 2>/dev/null) >&2
