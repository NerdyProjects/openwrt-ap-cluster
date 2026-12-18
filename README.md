# apcluster

Manage Wi-Fi, VLANs and channels of several OpenWrt access points in one place, without
a controller. All APs share one profile; edit it on any AP and the others follow. An
edit after which an AP can no longer reach its neighbours is undone there after
2 minutes and never spreads.

- the same Wi-Fi and VLANs on every AP, client isolation across all APs
- an AP can be the gateway of a network, also with WireGuard as uplink
- channel planning from who hears whom and from foreign networks
- new APs announce themselves and are adopted with one click
- program and firmware updates on all APs, one after another
- status page in LuCI: APs, radios, channel pictures, clients with throughput

## Requirements

| Where | What |
|---|---|
| APs | OpenWrt 25.12, DSA or swconfig |
| Packages | `ucode-mod-socket ucode-mod-digest ucode-mod-struct ucode-mod-nl80211 ucode-mod-uloop ucode-mod-ubus ucode-mod-uci ucode-mod-fs kmod-nft-bridge` |
| Optional | `owut` (firmware updates from the build server), `wireguard-tools` (gateway with WireGuard) |
| Keep | `firewall4`, also on plain APs |
| Network | all APs in the same untagged `lan`; neither DHCP nor a router is needed for that |
| Machine running `prepare.sh` | `sh`, `ssh-keygen`, GNU `tar` and `base64` |

## Installation

```sh
cp profile.example profile && vi profile
./prepare.sh -p profile
```

The first run creates `cluster.key` and `cluster.key.adopt`. Keep both: every device
needs the same ones. Without `-s`, `prepare.sh` takes the first public key in `~/.ssh`.

| File in `out/` | Purpose | Secret |
|---|---|---|
| `firstboot.sh` | Firmware Selector: AP for this cluster, SSH with your key only | no |
| `firstboot-generic.sh` | Firmware Selector: AP for any cluster, no password until adopted | no |
| `install.sh`, `bundle.tar.gz` | installation over SSH on a running device | yes |
| `files/` | overlay for the Image Builder | yes |

More options: `-a` plain AP (Image Builder), `-l` without the LuCI pages,
`-w file.conf` WireGuard file, `-k` other key file, `-o` other output directory.

### With the Firmware Selector

1. Add the packages, paste `firstboot.sh` or `firstboot-generic.sh` as the script to run
   on first boot, flash. The device becomes a plain AP: `lan` via DHCP, no DHCP server,
   hostname `ap-<end of MAC>`. Plug the uplink into a LAN port.
2. First AP or main router: `out/install.sh root@<address>`. Without IPv4, use
   link-local: `ping ff02::1%eth0` lists the devices, then `root@fe80::…%eth0`.
3. Every further AP shows up in LuCI under *Network → AP Cluster* in "Waiting for
   adoption". Check MAC and model, then click **Adopt**.

`firstboot-generic.sh` fits any cluster, so devices flashed with it can be kept in
stock. Until adoption, though, anyone on `lan` can log in without a password. Use it
only on a trusted network and adopt soon.

### With the Image Builder

```sh
make image PROFILE=… PACKAGES="…" FILES=/path/to/out/files
```

With `prepare.sh -a` the device turns into a plain AP on first boot. The image holds
the cluster key: set a root password, or share one through the profile.

### On a running device

```sh
out/install.sh [-a] [-i key] root@<address>
```

`-a` turns it into a plain AP. Running it again only replaces the program; key and
profile stay.

## Configuration

The profile lives in `/etc/config/apcluster_profile` and can be edited in LuCI under
*Profile*; `profile.example` has comments. Section names: `a-z`, `0-9`, `_`, at most
8 characters, unique across all types.

### `cluster`

| Option | Meaning |
|---|---|
| `country` | country code for all radios |
| `zonename`, `timezone` | time zone of all APs, pick it in LuCI; without, it is left alone |
| `management` | network in which the APs have their address; default `lan` |
| `address` | extra address always held by the leader, e.g. `192.168.1.5/24` |
| `replan` | hour of the daily channel planning |
| `root_password` | hash of the root password of all APs; set it in LuCI |
| `ssh_key` | public keys for root on all APs |

### `network` (one VLAN each)

| Option | Meaning |
|---|---|
| `vlan` | VLAN ID, 3–4094 |
| `gateway` | `external` (default) or the name of a `node` |
| `gateway_ip`, `gateway_mac` | gateway with `external`, needed for `isolate` |
| `subnet` | address of an AP gateway, e.g. `10.30.0.1/24` |
| `uplink` | AP gateway: firewall zone (default `wan`), `wireguard` or `none` |
| `wireguard` | file in `/etc/apcluster/wg/` without `.conf`; default: network name |
| `leasetime` | DHCP lease time, default `12h` |

`lan` always exists and stays untagged.

### `wifi`

| Option | Meaning |
|---|---|
| `ssid`, `key` | name and password (8–63 characters or 64 hex digits, up to 128 with SAE) |
| `encryption` | `psk2` (default), `sae-mixed`, `sae`, `owe`, `none` |
| `network` | network, default `lan` |
| `band` | `2g`, `5g`, `6g`; default 2.4 and 5 GHz |
| `isolate` | clients reach the gateway only, across all APs |
| `allow_ip`, `allow_mac` | reachable despite isolation, e.g. a printer |
| `node` | on some APs only, see below |
| `disabled` | switch off |

Other options (`hidden`, `ieee80211r`, …) go to `wifi-iface` unchanged. On 6 GHz, WPA2
becomes WPA3-SAE and an open network becomes OWE.

### `radio`

| Option | Meaning |
|---|---|
| `band` | required as soon as channels are given |
| `channels` | channels the planning may choose |
| `channel` | fixed channel; the radio is not planned (e.g. with mesh) |
| `width` | at most this width; less where radio or band cannot do it |
| `node` | on some APs only |

Other options (`txpower`, …) go to `wifi-device`. Later sections win.

### `node` (one AP)

| Option | Meaning |
|---|---|
| `mac` | MAC of `br-lan`, shown on the status page |
| `hostname` | name of the AP; also via the pencil on the status page |
| `trunk` | ports carrying all VLANs, otherwise all LAN ports; may include a mesh interface |
| `access` | `port:network`: port untagged in that network (DSA only) |

Only needed for names, exceptions and gateways. A mesh interface used as trunk needs
`option network 'lan'` and a fixed `option ifname` in its `wifi-iface`.

### More rules

| Topic | Rule |
|---|---|
| `node` lists | empty = all APs, `name` = only there, `!name` = everywhere but there |
| Gateway | `external`: the APs only pass the VLAN through. An AP as gateway gets an address, DHCP and a zone; from the network only DHCP and DNS are open on it. If a device already has the VLAN as an interface (main router), that one is used. |
| WireGuard | put the provider's `.conf` into `/etc/apcluster/wg/<network>.conf` on the gateway (or `prepare.sh -w`). It is not distributed. Without the tunnel the network is offline. |
| Isolation | Every AP looks up the MAC of `gateway_ip` by ARP every 10 s. Clients cannot pose as the gateway. Wired devices among each other are not covered. |
| Reachability | APs have an address in the `management` network only. With a network of its own, only SSH over link-local stays open on `lan`. |
| Channel planning | LuCI, `ubus call apcluster plan` or `replan`. The APs scan one after another (15 s each, without beacons meanwhile), one AP computes, and a plan at least 10 % better goes into the profile. On 5 GHz at 80 MHz one channel per block is enough: 36, 52, 100. |
| What apcluster changes | sections `cl_*`, radio options from the profile and, with VLANs on DSA, the device of `lan` (`br-lan.1`). Own interfaces, mesh and other SSIDs stay. |
| Immediate | password, SSH keys, name and time zone apply without the 2-minute trial. |

## Operation

```sh
ubus call apcluster status                 # everything the status page shows
uci set apcluster_profile.w_home.ssid=New && uci commit apcluster_profile
logread -e apclusterd
```

| What | How |
|---|---|
| Edit | Tried on the AP where it was made. If that AP reaches no neighbour afterwards, it is undone after 2 minutes (`/etc/apcluster/profile.rejected`). A single AP applies it right away. |
| Conflict | If a newer revision arrives from another AP during the trial, the own edit is not published (`/etc/apcluster/profile.conflict`). |
| Program update | bring the new version onto one AP (`install.sh`), then "Install version … on N other access points" on the status page or `ubus call apcluster update` |
| Firmware with owut | every AP has its image built by the build server, with its own packages. Needs `owut` and internet access on all APs. |
| Firmware with an image | upload a sysupgrade image in LuCI. Matching models only, checked with `sysupgrade -T`. The image must contain the packages listed above. |
| After `sysupgrade` | if the image lacks the program, it is restored from `/etc/apcluster/program.tar.gz` |
| Ports or radios changed | `service apcluster restart` on that AP |

Updates run one AP after another and stop at the first failure. The AP you click on can
be included as the last one.

## Security

- Whoever has `cluster.key` is part of the cluster and knows all Wi-Fi passwords.
  `cluster.key.adopt` opens every AP over SSH. If an AP is lost, change both keys and
  the passwords.
- Packets are encrypted and authenticated (HMAC-SHA256); replayed old packets are
  dropped.
- New devices announce themselves unauthenticated. So the cluster never adopts on its
  own, and a device announced from two addresses is not adopted at all.
- Updates check the host key of the target AP.
- When `PROTOCOL` in `apclusterd` changes, old and new APs no longer see each other:
  update them all promptly.

## Tests

`tests/deps.sh` builds libubox, libnl-tiny, uci, ubus and ucode into `tests/.deps`,
without root. It needs (Debian/Ubuntu) `git cmake gcc pkg-config libjson-c-dev libmd-dev
nftables jq`, plus `hostapd iw` for `wifi.sh`.

```sh
export PATH=$PWD/tests/.deps/bin:$PATH
ucode tests/seal.uc; ucode tests/plan.uc; ucode tests/stats.uc
ucode -L 'tests/fake/*.uc' tests/radio.uc
ucode tests/access.uc /tmp/access; ucode tests/cases.uc /tmp/cases
tests/cluster.sh          # 5 simulated APs, no root needed, about 15 min
sudo tests/wifi.sh        # real scans with mac80211_hwsim
```

The simulations run in namespaces of their own and touch neither `/etc` nor processes
of the host.
