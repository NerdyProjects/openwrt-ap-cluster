#!/bin/bash
# Channel planning with real scans: four nodes and a foreign AP on simulated radios.
# Needs root, hostapd, iw and the mac80211_hwsim module with at least 5 radios.
BIN=tests/bin-wifi MOCK=tests/wifi-mock.uc
. "$(dirname "$0")/lib.sh"

# radio <node> <phy number>: hands a simulated radio to a node
radio() { local dev=$(ls /sys/class/ieee80211/phy$2/device/net | head -1); iw phy phy$2 set netns name apc$1; ip -n apc$1 link set $dev name w_home-0; }
channel() { on $1 iw dev w_home-0 info | sed -n 's/.*channel \([0-9]*\) .*/\1/p'; }

NODES="1 2 3 4"
all() { local i; for i in $NODES; do "$@" $i || return 1; done; }	# all <function>: for every node
on_air() { [ -n "$(channel $1)" ]; }
settled() { [ "$(status $1 | jq -c '[.trial,(.nodes|length),([.nodes[].applied]|all)]')" = "[null,4,true]" ]; }
same_profile() { cmp -s $W/2/config/apcluster_profile $W/$1/config/apcluster_profile; }
hears_all() { [ "$(status 2 | jq -c ".nodes[]|select(.id==\"02:00:00:00:00:0$1\").radios[0].scan|[(.heard|length),(.foreign|keys)]")" = '[3,["6"]]' ]; }

# Only simulated radios: a real Wi-Fi card of this computer stays where it is.
PHYS=($(for p in /sys/class/ieee80211/phy*; do readlink -f $p/device | grep -q hwsim && echo ${p##*phy}; done | sort -n))
[ ${#PHYS[@]} -ge 5 ] || { echo "needs 5 mac80211_hwsim radios: modprobe mac80211_hwsim radios=5"; exit 1; }
for i in $NODES; do node $i dsa $KEY $((500-i)); sed -i '/radio1/,$d' $W/$i/config/wireless
	cat > $W/$i/config/apcluster_profile <<P
config wifi 'w_home'
	option ssid 'Home'
	option key 'secret-home'
config radio
	option band '2g'
	list channels '1'
	list channels '6'
	list channels '11'
P
	radio $i ${PHYS[$((i-1))]}
done
ip netns add apc5; radio 5 ${PHYS[4]}	# the neighbour next door, on channel 6
printf 'interface=w_home-0\ndriver=nl80211\nssid=Neighbour\nhw_mode=g\nchannel=6\n' > $W/foreign.conf
ip netns exec apc5 hostapd -B $W/foreign.conf >/dev/null
for i in $NODES; do start $i; done
wait_for 60 "all nodes are on air" 'all on_air'
check "unplanned, nodes 1 and 4 share a channel" '[ "$(channel 1)" = "$(channel 4)" ]'
wait_for 60 "trials are over" 'all settled'
T=$(date +%s); on 2 ubus call apcluster plan >/dev/null
wait_for 90 "all have scanned and the plan is ready" 'grep -q "new channel plan" $W/2/log'
echo "      took $(( $(date +%s) - T )) s:"; grep -h scanned $W/[1-4]/log | sort | sed "s/^/      /"
check "one after another, about 15 s apart" '[ "$(grep -h scanned $W/[1-4]/log | sort | awk "NR>1 && \$1-p<12 {bad=1} {p=\$1} END {print NR, bad+0}")" = "4 0" ]'
check "everyone hears the three others and the neighbour on 6" 'all hears_all'
wait_for 120 "everyone uses the plan" 'all same_profile && all settled && [ "$(rev 1)" = 1 ]'
C=$(all channel | sort -n | xargs); echo "      channels: $C"
check "spread evenly, at most one next to the neighbour" '[[ "$C" =~ ^(1 1 11 11|1 1 6 11|1 6 11 11)$ ]]'
on 4 ubus call apcluster plan >/dev/null
wait_for 90 "planning again, started on another node" 'grep -q "fine as they are" $W/4/log'
check "changes nothing" '[ "$(rev 4)" = 1 ]'
check "no crashes" '! grep -iE "error|exception|left-hand|null value|unfinished|cannot scan" $W/[1-4]/log'
[ $FAIL = 0 ] && echo "all passed"
exit $FAIL
