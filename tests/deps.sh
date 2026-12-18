#!/bin/sh
# Builds what the simulations need from OpenWrt into tests/.deps, without root:
# libubox, libnl-tiny, uci, ubus and ucode. Needs git, cmake, gcc, pkg-config,
# libjson-c-dev and libmd-dev. tests/lib.sh picks the result up by itself.
set -e
P=$(cd "$(dirname "$0")" && pwd)/.deps
mkdir -p "$P/src"

# build <name> <git url> [cmake options]
build() {
	n=$1 url=$2
	shift 2
	[ -d "$P/src/$n" ] || git clone -q --depth 1 "$url" "$P/src/$n"
	cmake -S "$P/src/$n" -B "$P/src/$n/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$P" \
		-DCMAKE_PREFIX_PATH="$P" -DCMAKE_INSTALL_RPATH="$P/lib" "$@" >/dev/null
	cmake --build "$P/src/$n/build" -j"$(nproc)" >/dev/null
	cmake --install "$P/src/$n/build" >/dev/null
	echo "built $n $(git -C "$P/src/$n" log -1 --format='%h %cs')" >&2
}

build libubox https://git.openwrt.org/project/libubox.git -DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF
build libnl-tiny https://git.openwrt.org/project/libnl-tiny.git
build uci https://git.openwrt.org/project/uci.git -DBUILD_LUA=OFF
build ubus https://git.openwrt.org/project/ubus.git -DBUILD_LUA=OFF -DBUILD_EXAMPLES=OFF
build ucode https://github.com/jow-/ucode.git -DFFI_SUPPORT=OFF -DZLIB_SUPPORT=OFF

# The modules where ucode looks for them, as on a device.
mkdir -p "$P/share/ucode"
ln -sfn "$(dirname "$P")/../files/usr/share/ucode/apcluster" "$P/share/ucode/apcluster"
"$P/bin/ucode" -e 'import "apcluster.seal"; import "nl80211"; import "uci"; import "ubus"; import "digest";' &&
	echo "ready: $P" >&2
