# Shared by the simulations: nodes as network and mount namespaces.
cd "$(dirname "$0")/.." || exit 1
# Tools built by tests/deps.sh come first.
[ -d tests/.deps ] && export PATH=$PWD/tests/.deps/bin:$PWD/tests/.deps/sbin:$PATH
export PATH=$PATH:/usr/sbin:/sbin

# The run never touches the host: it has its own mount namespace with its own /run
# and a writable /etc that links to the real one. Without root it is also a user
# namespace with its own network; as root (tests/wifi.sh) it keeps the host's
# network, where the simulated radios are.
if [ "$(id -u)" != 0 ]; then
	exec env APC_USERNS=1 APC_PRIVATE=1 unshare -rnm --propagation private "$0" "$@"
elif [ "$APC_PRIVATE" != 1 ]; then
	exec env APC_PRIVATE=1 unshare -m --propagation private "$0" "$@"
fi
if [ "$APC_PRIVATE" = 1 ]; then
	ETC=$(mktemp -d)
	mkdir $ETC/host $ETC/etc
	mount --bind /etc $ETC/host
	for f in /etc/* /etc/.[!.]*; do [ -e "$f" ] && ln -s "$ETC/host/${f#/etc/}" $ETC/etc/; done
	rm -f $ETC/etc/shadow; touch $ETC/etc/shadow
	mount --bind $ETC/etc /etc
	mount -t tmpfs tmpfs /run
	[ "$APC_USERNS" = 1 ] && ip link set lo up
fi
# Removes that /etc again. Never rm -r: $ETC/host is the real /etc until unmounted.
uncover_etc() {
	[ -n "$ETC" ] || return 0
	umount /etc 2>/dev/null
	umount $ETC/host 2>/dev/null || return 0
	find $ETC -depth -mindepth 1 \( -type l -o -type f -o -type d -empty \) -delete 2>/dev/null
	rmdir $ETC 2>/dev/null
}

W=$(mktemp -d); SRC=$PWD; FAIL=0
KEY=0123456789abcdef0123456789abcdef
# Everything started in the test's namespaces goes at the end, also when the run
# is interrupted: the nodes' loops would restart their daemons otherwise. Only
# processes in them: as root, the host's own hostapd and the like stay alone.
reap() { local ns p me
	for ns in $(ip netns list 2>/dev/null | awk '{print $1}'); do
		p=$(ip netns pids $ns 2>/dev/null); [ -z "$p" ] || kill -9 $p 2>/dev/null
	done
	[ "$APC_USERNS" = 1 ] || return 0; me=$(readlink /proc/$$/ns/user)
	for p in /proc/[0-9]*; do [ "${p#/proc/}" != $$ ] && [ "$(readlink $p/ns/user 2>/dev/null)" = "$me" ] && kill -9 ${p#/proc/} 2>/dev/null; done; }
trap 'exit 1' INT TERM
trap 'kill $(jobs -p) 2>/dev/null; reap; for i in 1 2 3 4; do ip netns del apc$i 2>/dev/null; done; ip netns del apc5 2>/dev/null; ip netns del apcrec 2>/dev/null; ip netns del apcsw 2>/dev/null; uncover_etc; rmdir /tmp/.uci 2>/dev/null; [ $FAIL = 0 ] && rm -rf $W || echo "logs: $W"' EXIT

check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; FAIL=1; tail -n 15 $W/*/log; exit 1; fi; }
on() { local n=$1; shift; nsenter -t $(cat $W/$n/pid) -m -n -- "$@"; }
status() { on $1 ubus call apcluster status; }
rev() { status $1 | jq .rev; }
wait_for() { local t=$1 what=$2; shift 2; for ((i=0;i<t;i++)); do eval "$*" && break; sleep 1; done; check "$what (${i}s)" "$*"; }

ip netns add apcsw; ip -n apcsw link add br0 type bridge; ip -n apcsw link set br0 up

# node <number> <dsa|swconfig> <key> <priority>: creates the device
node() {
	local n=$1 kind=$2 key=$3 prio=$4 d=$W/$1
	mkdir -p $d/{config,apcluster,tmp,run,dropbear}
	ip netns add apc$n
	ip link add uplink netns apc$n type veth peer name p$n netns apcsw
	ip -n apcsw link set p$n master br0 up
	ip -n apc$n link add br-lan type bridge
	ip -n apc$n link set br-lan address 02:00:00:00:00:0$n
	ip -n apc$n link set uplink master br-lan up; ip -n apc$n link set br-lan up; ip -n apc$n link set lo up
	cp tests/fixtures/$kind/* $d/config/; mv $d/config/board.json $d/board.json
	printf "config node 'main'\n\toption key '$key'\n\toption priority '$prio'\n" > $d/config/apcluster
	touch $d/config/apcluster_profile
	echo "root:x:0:0::/root:/bin/sh" > $d/shadow
}
start() {
	local n=$1 d=$W/$1
	ip netns exec apc$n unshare -m bash -c "
		mount --make-rprivate /; mkdir -p /etc/config /etc/apcluster /etc/dropbear /var/run/ubus /tmp/apcluster; touch /etc/board.json
		mount --bind $d/config /etc/config; mount --bind $d/apcluster /etc/apcluster
		mount --bind $d/run /var/run/ubus; mount --bind $d/board.json /etc/board.json; mount --bind $d/shadow /etc/shadow
		mount --bind $d/tmp /tmp/apcluster; mount --bind $d/dropbear /etc/dropbear
		mkdir -p /tmp/.uci 2>/dev/null; mount -t tmpfs tmpfs /tmp/.uci	# uncommitted uci changes stay per node
		export PATH=$SRC/${BIN:-tests/bin}:\$PATH; echo \$\$ > $d/pid
		ubusd & sleep 0.3; ucode $SRC/${MOCK:-tests/mock.uc} & sleep 0.3
		while :; do $SRC/files/usr/sbin/apclusterd; sleep 1; done" 2>&1 | while read -r l; do printf "%(%s)T %s\n" -1 "$l"; done >>$d/log &
	sleep 1
}
stop() { on $1 pkill --ns $(cat $W/$1/pid) --nslist mnt . 2>/dev/null; kill -9 $(cat $W/$1/pid) 2>/dev/null; }

