#!/usr/bin/env python3
"""Read-only VC220 diagnostic capture. Requires Paramiko and a known SSH key."""
import argparse
from datetime import datetime, timezone
import getpass
import json
import math
import os
from pathlib import Path
import re
import socket
import struct
import time

import paramiko


SAMPLE = r"""
test "$(cat /tmp/sysinfo/board_name)" = tplink,vc220-g3u-v2 || exit 2
cat /proc/sys/kernel/random/boot_id
cut -d' ' -f1 /proc/uptime
echo "available_kB $(awk '/MemAvailable:/{print $2}' /proc/meminfo)"
echo "wan_rx $(cat /sys/class/net/wan/statistics/rx_bytes)"
echo "wan_down $(cat /sys/class/net/wan/carrier_down_count)"
echo "wan_s $(ubus -t 2 call network.interface.wan status | awk '/"uptime"/{print int($2)}')"
echo "watchdog $(ubus -t 2 call system watchdog | awk -F'"' '/"status"/{print $4}')"
awk '
NR == 1 {
    for (i = 1; i <= NF; i++)
        if ($i ~ /^CPU[0-9]+$/) cpu[i] = tolower($i)
    cols = NF
    next
}
$1 ~ /^[0-9]+:$/ && ($NF == "mt7615e" || $NF == "econet_eth-0.0" ||
                        $NF == "timer" || $(NF-1) == "IPI") {
    name = $NF
    split_irq = (name == "timer")
    if ($(NF-1) == "IPI") {
        if (name != "call" && name != "resched") next
        name = "ipi_" name
        split_irq = 1
    }
    total = 0
    for (i = 1; i <= cols; i++) {
        count = $(i+1)
        if (!cpu[i] || count !~ /^[0-9]+$/) continue
        total += count
        if (split_irq) printf "irq_%s_%s %s\n", name, cpu[i], count
    }
    if (name == "timer" || !split_irq) printf "irq_%s %.0f\n", name, total
}' /proc/interrupts
awk '/^(whnat_enabled |whnat_ipv6 |whnat_down |whnat_down6 |whnat_fallback |whnat_dropped |cache_flush_timeout |active_flows |bind_ok |flow_add |flow_del )/{print $1,$3}' /sys/kernel/debug/econet_eth_ppe/stats
awk '$1 == "oom_kill" {print $1,$2}' /proc/vmstat
awk '
$1 ~ /^[0-9]+$/ && $2 == "|" && $3 ~ /^[0-9]+$/ {
    print "txq_5g_" $1, $3
    sum += $3
    rows++
}
END {if (rows) print "txq_5g", sum+0}' /sys/kernel/debug/ieee80211/phy1/mt76/xmit-queues
for dev in eth0 eth1 phy1-ap0; do
    mask=/sys/class/net/$dev/queues/rx-0/rps_cpus
    if [ -r "$mask" ] && read -r value < "$mask"; then
        echo "rps_$dev 0x$value"
    fi
done
for n in 0 1; do
    a=phy$n-ap0
    echo "ap$n $(ubus -t 2 call hostapd.$a get_status 2>/dev/null | awk -F'"' '/"status"/{print $4}')"
    timeout 2 iw dev "$a" station dump 2>/dev/null | awk -v n="$n" '
      /^Station /{c++} /tx bytes:/{b+=$3} /tx retries:/{r+=$3} /tx failed:/{f+=$3}
      END{printf "clients%d %d\ntx_bytes%d %.0f\nretries%d %d\nfailed%d %d\n",n,c,n,b,n,r,n,f}'
done
echo vc220_sample_end
"""

# Fixed filters avoid recording customer configuration or unrelated system logs.
ERRORS = r"""
for file in /sys/fs/pstore/*; do
    test -f "$file" || continue
    echo "pstore $(basename "$file")"
    grep -Ei 'QDMA RX refill|invalid TX DMA cursor|timeout waiting for MCU reset|call trace|\[<[[:xdigit:]]+>\] [[:alnum:]_.]+[+]|(epc|ra)[[:space:]]+:[[:space:]]+[[:xdigit:]]+ |bus error, epc|kernel panic|oops:|lockup|rcu.*stall|watchdog|reboot:|WHNAT (phy|off)|ecc:|out of memory|oom-kill|blocked for more than|econet_ptm: (reset failed|MAC idle timeout)' "$file" | tail -80
done
"""
LIVE = r"""dmesg | grep -Ei 'QDMA RX refill|invalid TX DMA cursor|timeout waiting for MCU reset|mt7663:|cache flush timeout|WARNING: CPU|soft lockup|hard lockup|rcu.*stall|out of memory|oom-kill|blocked for more than|econet_ptm: (reset failed|MAC idle timeout)' | tail -8"""


class IncompleteSample(EOFError):
    """A channel closed before the command returned a complete sample."""


def read(client, script):
    _, stdout, stderr = client.exec_command(script, timeout=10)
    data = stdout.read().decode("utf-8", "replace")
    deadline = time.monotonic() + 5
    while not stdout.channel.exit_status_ready():
        if time.monotonic() >= deadline:
            raise IncompleteSample("SSH çıkış durumu zaman aşımı")
        time.sleep(0.05)
    status = stdout.channel.recv_exit_status()
    if status == -1:
        raise IncompleteSample("SSH çıkış durumu alınamadı")
    if status:
        raise RuntimeError("Cihaz veya komut doğrulanamadı")
    return data


def parse_sample(data):
    lines = data.splitlines()
    if len(lines) < 3 or lines[-1] != "vc220_sample_end" or not lines[0].strip():
        raise IncompleteSample("Eksik cihaz örneği")
    try:
        uptime = float(lines[1])
    except ValueError as error:
        raise IncompleteSample("Çalışma süresi okunamadı") from error
    if not math.isfinite(uptime) or uptime < 0:
        raise IncompleteSample("Geçersiz çalışma süresi")
    sample = {"boot": lines[0], "uptime": uptime}
    for line in lines[2:-1]:
        key, _, value = line.partition(" ")
        sample[key] = int(value) if value.isdigit() else value or None
    return sample


def scrub(text):
    return re.sub(r"(?i)(?:[0-9a-f]{2}:){5}[0-9a-f]{2}", "[station]", text)


def collect(args, password):
    previous = None
    client = None
    stop = time.monotonic() + args.seconds
    with args.output.open("x", encoding="utf8") as log:
        try:
            while time.monotonic() < stop:
                record = {"utc": datetime.now(timezone.utc).isoformat()}
                try:
                    if client is None:
                        client = paramiko.SSHClient()
                        client.load_system_host_keys(str(Path.home()/".ssh"/"known_hosts"))
                        sock = socket.socket()
                        try:
                            sock.settimeout(5)
                            if args.if_index:
                                sock.setsockopt(socket.IPPROTO_IP, 31, struct.pack("!I", args.if_index))
                            if args.source:
                                sock.bind((args.source, 0))
                            sock.connect((args.host, 22))
                            client.connect(args.host, username="root", password=password,
                                           sock=sock, look_for_keys=False, allow_agent=False,
                                           timeout=5, auth_timeout=6, banner_timeout=6)
                        except Exception:
                            sock.close()
                            raise
                    record.update(parse_sample(read(client, SAMPLE)))
                    boot = record["boot"]
                    if boot != previous:
                        record["pstore"] = scrub(read(client, ERRORS))
                        record["event"] = "new_boot" if previous else "start"
                        previous = boot
                    record["warnings"] = scrub(read(client, LIVE))
                except (paramiko.AuthenticationException, paramiko.BadHostKeyException):
                    raise
                except (OSError, EOFError, paramiko.SSHException) as error:
                    if "known_hosts" in str(error):
                        raise
                    record["error"] = type(error).__name__
                    if client is not None:
                        client.close()
                        client = None
                log.write(json.dumps(record, ensure_ascii=False) + "\n")
                log.flush()
                print(record["utc"], record.get("event", record.get("error", "ok")),
                      record.get("uptime"), record.get("whnat_down"), flush=True)
                time.sleep(max(0, min(args.interval, stop - time.monotonic())))
        finally:
            if client is not None:
                client.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--host", default="192.168.2.1")
    parser.add_argument("--source", help="Local IPv4 address on the router-facing interface")
    parser.add_argument("--if-index", type=int, help="Windows IPv4 interface index")
    parser.add_argument("--seconds", type=int, default=1800)
    parser.add_argument("--interval", type=float, default=5)
    args = parser.parse_args()
    if args.if_index and os.name != "nt":
        parser.error("--if-index requires Windows")
    if args.interval < 1 or args.seconds <= 0:
        parser.error("Use a positive duration and an interval of at least one second")
    collect(args, getpass.getpass("SSH parolası "))


if __name__ == "__main__":
    main()
