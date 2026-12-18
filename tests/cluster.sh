#!/bin/bash
# Simulated cluster: every node has its own network and mount namespace, its own
# ubusd and /etc/config. netifd and hostapd are mocked, everything else is real.
# Needs root, iproute2, nft, ubusd, uci and ucode. Usage: tests/cluster.sh
. "$(dirname "$0")/lib.sh"

node 1 dsa $KEY 500; node 2 swconfig $KEY 100; node 3 dsa $KEY 200; node 4 dsa ffffffffffffffffffffffffffffffff 900
cp tests/fixtures/profile $W/1/config/apcluster_profile		# seed, as if built into the image
start 1
wait_for 60 "single node applies its seed" '[ "$(on 1 uci -q get network.cl_guest.device)" = br-lan.20 ]'
start 2; start 3; start 4
wait_for 30 "unprovisioned swconfig node receives profile" '[ -s $W/2/config/apcluster_profile ]'
wait_for 30 "unprovisioned DSA node receives profile" 'cmp -s $W/1/config/apcluster_profile $W/3/config/apcluster_profile'
check "node with a wrong key gets nothing" '[ ! -s $W/4/config/apcluster_profile ]'
wait_for 70 "changes are confirmed" '[ "$(status 2 | jq .trial)" = null ] && [ "$(status 3 | jq .trial)" = null ] && grep -q confirmed $W/2/log $W/3/log'
check "everyone agrees on the leader" '[ "$(for i in 1 2 3; do status $i | jq -r ".nodes[]|select(.leader).id"; done | sort -u)" = 02:00:00:00:00:01 ]'
check "leader holds the cluster address, as /32 in its own subnet" 'ip -n apc1 addr show br-lan | grep -q "10.9.9.9/32" && ! ip -n apc2 addr show br-lan | grep -q 10.9.9.9'
check "every node sees all clients" '[ "$(status 2 | jq "[.nodes[].wifi[].clients[]]|length")" = 3 ]'
wait_for 25 "a node hears another node's client probing, and tells the others" '[ "$(status 2 | jq -c ".nodes[]|select(.id==\"02:00:00:00:00:01\").sightings[\"aa:bb:cc:00:00:02\"][\"5g\"][0]")" = -61 ]'
check "a node's own clients are not reported as sightings" '[ "$(status 2 | jq -c ".nodes[]|select(.id==\"02:00:00:00:00:01\").sightings[\"aa:bb:cc:00:00:01\"]")" = null ]'
# The mock's counters grow by 1000 and 3000 bytes per second: 8 and 24 kbit/s.
wait_for 25 "throughput of a client on another node" 'status 2 | jq -e "[.nodes[]|select(.self|not).wifi[].clients[]|select(.rx_bps>6000 and .rx_bps<10000 and .tx_bps>18000 and .tx_bps<30000)]|length>0" >/dev/null'

# Samples how many nodes hold the cluster address, every 0.2 s
holders() { local n=0 i; for i in 1 2 3; do ip -n apc$i addr show br-lan | grep -q 10.9.9.9 && n=$((n+1)); done; echo $n; }
sample() { : > $W/holders; while :; do holders; sleep 0.2; done >> $W/holders & SP=$!; }
most() { kill $SP; sort -n $W/holders | tail -1; }
daemon() { for p in $(ip netns pids apc$1); do tr "\0" " " </proc/$p/cmdline | grep -q "^ucode.*apclusterd" && echo $p; done; }
sample; kill $(daemon 2); sleep 45
check "restarting a weaker node never duplicates the address" '[ $(most) = 1 ]'
sample; T=$(date +%s); kill $(daemon 1); sleep 1
wait_for 8 "a clean stop hands the address over at once" 'ip -n apc3 addr show br-lan | grep -q 10.9.9.9'
wait_for 45 "the restarted leader takes it back" 'ip -n apc1 addr show br-lan | grep -q 10.9.9.9 && [ "$(status 2 | jq -r ".nodes[]|select(.leader).id")" = 02:00:00:00:00:01 ]'
check "never two holders meanwhile" '[ $(most) = 1 ]'

on 3 uci set apcluster_profile.w_home.ssid=New; on 3 uci commit apcluster_profile
wait_for 60 "edit on a non-leader reaches all nodes" '[ "$(on 1 uci -q get wireless.cl_w_home_0.ssid)" = New ] && [ "$(on 2 uci -q get wireless.cl_w_home_0.ssid)" = New ]'
wait_for 60 "trial ends" '[ "$(status 1 | jq .trial)" = null ] && [ "$(status 2 | jq .trial)" = null ] && [ "$(status 3 | jq .trial)" = null ]'

H='$5$salt$0123456789abcdefghijABCDEFGHIJ./xyz'; K='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest admin@test'
on 3 uci set apcluster_profile.cluster.root_password="$H"; on 3 uci add_list apcluster_profile.cluster.ssh_key="$K"; on 3 uci commit apcluster_profile
wait_for 90 "root password and SSH key reach every node" '(for i in 1 2 3; do grep -qF "root:$H:" $W/$i/shadow && grep -qxF "$K" $W/$i/dropbear/authorized_keys || exit 1; done)'
on 1 ubus call apcluster rename '{"mac":"02:00:00:00:00:02","name":"Cellar-AP"}' >/dev/null
on 1 uci set apcluster_profile.cluster.zonename=Europe/Berlin; on 1 uci set apcluster_profile.cluster.timezone=CET-1CEST,M3.5.0,M10.5.0/3; on 1 uci commit apcluster_profile
wait_for 90 "a node renamed on another one takes the name, and all take the time zone" '[ "$(on 2 uci -q get system.@system[0].hostname)" = Cellar-AP ] && [ "$(status 3 | jq -r ".nodes[]|select(.id==\"02:00:00:00:00:02\").name")" = Cellar-AP ] && (for i in 1 2 3; do [ "$(on $i uci -q get system.@system[0].zonename)" = Europe/Berlin ] || exit 1; done)'
on 3 uci del_list apcluster_profile.cluster.ssh_key="$K"; on 3 uci commit apcluster_profile
wait_for 90 "a key taken out of the profile goes everywhere" '! grep -qF "$K" $W/[123]/dropbear/authorized_keys'
wait_for 60 "trial ends" '[ "$(status 1 | jq .trial)" = null ] && [ "$(status 2 | jq .trial)" = null ] && [ "$(status 3 | jq .trial)" = null ]'

R=$(rev 1); on 1 uci set apcluster_profile.w_home.key=short; on 1 uci commit apcluster_profile; sleep 12
check "invalid profile is not published" '[ "$(rev 2)" = $R ] && status 1 | grep -q "8 to 63"'
on 1 uci set apcluster_profile.w_home.key=good-again; on 1 uci commit apcluster_profile
wait_for 90 "corrected profile is published and applied" '[ "$(on 2 uci -q get wireless.cl_w_home_0.key)" = good-again ] && [ "$(status 1 | jq .trial)" = null ] && [ "$(status 2 | jq .trial)" = null ] && [ "$(status 3 | jq .trial)" = null ]'

stop 1
wait_for 60 "leader fails, node 3 takes over" '[ "$(status 2 | jq -r ".nodes[]|select(.leader).id")" = 02:00:00:00:00:03 ] && ip -n apc3 addr show br-lan | grep -q 10.9.9.9'
on 2 uci set apcluster_profile.cluster.country=AT; on 2 uci commit apcluster_profile
wait_for 60 "changes work without the old leader" '[ "$(on 3 uci -q get wireless.radio0.country)" = AT ] && [ "$(status 3 | jq .trial)" = null ] && [ "$(status 2 | jq .trial)" = null ]'
start 1
wait_for 60 "returning node catches up and leads again" 'cmp -s $W/1/config/apcluster_profile $W/2/config/apcluster_profile && [ "$(status 2 | jq -r ".nodes[]|select(.leader).id")" = 02:00:00:00:00:01 ]'
wait_for 60 "trial ends" '[ "$(status 1 | jq .trial)" = null ]'

N=$(grep -c "applying profile" $W/2/log); for p in $(ip netns pids apc2); do tr "\0" " " </proc/$p/cmdline | grep -q "^ucode.*apclusterd" && kill $p; done
wait_for 30 "daemon restart changes nothing" '[ "$(status 2 | jq ".nodes|length")" = 3 ] && [ "$(status 2 | jq .trial)" = null ] && [ $(grep -c "applying profile" $W/2/log) = $N ]'
cp $W/3/config/network $W/before; R=$(rev 1)	# the mock cuts the link while VLAN 666 exists
on 3 uci set apcluster_profile.bad=network; on 3 uci set apcluster_profile.bad.vlan=666; on 3 uci commit apcluster_profile
wait_for 60 "breaking edit is tried on its own node" 'grep -q 666 $W/3/config/network'
wait_for 160 "and undone there" 'cmp -s $W/before $W/3/config/network && ! grep -q bad $W/3/config/apcluster_profile'
wait_for 60 "nodes find each other again" '[ "$(status 3 | jq ".nodes|length")" = 3 ]'
check "the bad edit never spread" '[ "$(rev 1)" = $R ] && ! grep -q 666 $W/[12]/config/network'
check "the rollback is reported and the edit kept" 'status 3 | grep -q "undone" && grep -q bad $W/3/apcluster/profile.rejected'
on 3 uci set apcluster_profile.new=network; on 3 uci set apcluster_profile.new.vlan=50; on 3 uci commit apcluster_profile
wait_for 90 "a good edit afterwards reaches everyone" 'grep -q cl_VLAN50 $W/1/config/network && grep -q cl_VLAN50 $W/2/config/network && ! status 3 | grep -qE "undone|rolled back"'
W3=$(status 3 | jq -c .warnings)	# nothing answers ARP for the VPN gateway in this simulation
check "only the expected warning is left: $W3" '[ "$(status 3 | jq ".warnings|length")" = 1 ] && status 3 | grep -q "10.30.0.1 .* does not answer"'

# A listener on the switch records a planning round and plays it back later.
scans() { cat $W/[123]/log | grep -c scanned; }
ip netns add apcrec; ip link add rec netns apcrec type veth peer name prec netns apcsw
ip -n apcsw link set prec master br0 up; ip -n apcrec link set rec up; sleep 3
S0=$(scans); ip netns exec apcrec ucode tests/replay.uc record rec 50 $W/recorded & REC=$!
sleep 1; on 1 ubus call apcluster plan >/dev/null; wait $REC
S1=$(scans)
check "a planning round was recorded ($((S1-S0)) scans, $(wc -l < $W/recorded) packets)" '[ $((S1-S0)) = 3 ] && grep -q "channels are fine" $W/1/log'
ip netns exec apcrec ucode tests/replay.uc play rec $W/recorded; sleep 50
check "played back packets change nothing" '[ $(scans) = $S1 ] && [ "$(status 2 | jq ".nodes|length")" = 3 ]'

A='{"mac":"02:00:00:00:00:99","model":"Test<b>AP","hostname":"ap-000099","open":true}'
for i in 1 2; do ip netns exec apcrec ucode tests/replay.uc announce rec "$A"; sleep 1; done
wait_for 10 "a device waiting for adoption is listed, its text cleaned" '[ "$(status 1 | jq -c ".candidates[]|[.mac,.model,.open]")" = "[\"02:00:00:00:00:99\",\"TestbAP\",true]" ]'
check "adopting needs the adoption key" 'on 1 ubus call apcluster adopt "{\"mac\":\"02:00:00:00:00:99\"}" | grep -q "adopt.key is missing"'

node 5 dsa $KEY 50; printf "config network 'broken'\n\toption vlan '2'\n" > $W/5/config/apcluster_profile; start 5
wait_for 60 "a node with a broken seed still gets the profile" 'cmp -s $W/1/config/apcluster_profile $W/5/config/apcluster_profile'
check "no crashes" '! grep -iE "error|exception|left-hand|null value" $W/[1235]/log'
[ $FAIL = 0 ] && echo "all passed"
exit $FAIL
