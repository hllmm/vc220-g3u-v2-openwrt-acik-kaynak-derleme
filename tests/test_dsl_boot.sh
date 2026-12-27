#!/bin/sh
# Run with OpenWrt's functions.sh in bash or BusyBox ash. No live module operations.
set -e
service=${1:-overlay/package/kernel/econet-ptm/files/ecnt_dsl.init}
lib=${2:-/lib/functions.sh}
work=$(mktemp -d)
trap 'rm -f "$work/init" "$work/cmd" "$work/calls"; rmdir "$work"' EXIT
sed -e "s|/proc/ecnt_dsl/cmd|$work/cmd|g" -e "s|/sys/module/|$work/|g" \
    -e "s|/proc/ecnt_ptm/reset|$work/reset|g" "$service" > "$work/init"
IPKG_INSTROOT="$work"
. "$lib"
. "$work/init"
config_load() { return 0; }
logger() { :; }
ip() { :; }
insmod() {
	local name=${1##*/}
	echo "$name" >> "$work/calls"
	[ "$name" != "$reject" ] || return 1
	: > "$work/cmd"
}
run_case() {
	local dev="$1" auto="$2" expected="$3" key="${4:-device}"
	CONFIG_SECTIONS=
	config interface wan
	option "$key" "$dev"
	option auto "$auto"
	config device physical
	option name eth1
	config interface wan6
	option device '@wan'
	if [ -n "$5" ]; then
		config interface extra
		option device "$5"
	fi
	rm -f "$work/cmd"
	: > "$work/calls"
	reject=
	case "$expected" in
		off)
			start
			[ ! -s "$work/calls" ] && [ ! -f "$work/cmd" ] || exit 1 ;;
		on)
			start
			[ "$(cat "$work/calls")" = "$(printf 'ecnt_dmt_612.ko\neconet_ptm.ko')" ]
			[ "$(cat "$work/cmd")" = multimode ] ;;
		fail)
			reject=ecnt_dmt_612.ko
			if start; then exit 1; fi
			[ "$(cat "$work/calls")" = ecnt_dmt_612.ko ] ;;
	esac
	echo "OK $dev $auto $expected $key $5"
}
run_case wan.35 1 off
run_case wan 1 off
run_case eth10.35 1 off
run_case eth1.35 0 off
run_case eth1.35 1 on
run_case eth1 1 on
run_case eth1.35 1 on ifname
run_case wan.35 1 on device eth1.100
run_case eth1.35 1 fail
