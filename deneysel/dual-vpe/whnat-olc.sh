#!/bin/sh
# Read-only. Run on the VC220 while a 5 GHz client generates routed traffic.
set -eu
fail() { echo "$*" >&2; exit 1; }
[ "$#" = 2 ] || fail "Kullanım: sh whnat-olc.sh saniye istemci-IPv4"
seconds=$1
ip=$2
case "$seconds" in ''|0*|*[!0-9]*|?????*) fail "Süre 1-3600 saniye olmalı" ;; esac
[ "$seconds" -le 3600 ] || fail "En fazla 3600 saniye"
echo "$ip" | awk -F. 'NF != 4 {exit 1}
    {for (i=1;i<=4;i++) if ($i !~ /^[0-9]+$/ || $i>255) exit 1}
    END {if (NR != 1) exit 1}' || fail "Geçersiz istemci IPv4 adresi"
[ "$(cat /tmp/sysinfo/board_name)" = tplink,vc220-g3u-v2 ] || fail "Yanlış kart"
[ "$(cat /sys/devices/system/cpu/online)" = 0-1 ] || fail "İki VPE çevrimiçi değil"
ppe=/sys/kernel/debug/econet_eth_ppe
control=/sys/class/net/eth0/device/whnat
[ -r "$control" ] && [ -r "$ppe/stats" ] && [ -r "$ppe/entries" ] ||
    fail "09, PPE ve debugfs gerekli"

snapshot() {
    printf 'WHNAT arayüzü (0 kapalı) = '
    cat "$control"
    awk '/^(whnat_|check_skip|bind_ok|bind_miss|active_flows)/ {print}' "$ppe/stats"
    awk -v ip="$ip" '/ BND IPv4-/ {
        split($4,a,":"); split($6,b,"->"); split(b[2],c,":")
        if ($NF=="whnat=up" && a[1]==ip) up++
        if ($NF=="whnat=down" && c[1]==ip) down++
    } END {printf "İstemci BND  indirme=%d gönderme=%d\n",down,up}' "$ppe/entries"
    awk '/(phy[01]-ap[0-9]|wlan[0-9]|wan|eth[01]):/ {
        print $1,"rx_bytes=" $2,"rx_drop=" $5,"tx_bytes=" $10,"tx_drop=" $13
    }' /proc/net/dev
    for file in /sys/kernel/debug/ieee80211/phy*/mt76/tx_hang_reset; do
        [ -r "$file" ] || continue
        printf '%s ' "$file"
        cat "$file"
    done
    dmesg | grep -Ei 'WHNAT|EN751221 PPE|Oops|Call Trace|watchdog|tx.*(hang|timeout)|mt76.*(reset|error|timeout)' | tail -15
}

snapshot
# Aggregate and per-CPU utilization, excluding idle and iowait, as in olc.sh.
awk -v seconds="$seconds" '
function sample(i,  n, name, j, total, idle, d, load) {
    n=0
    while ((getline < "/proc/stat")>0 && $1 ~ /^cpu[01]?$/) {
        name=$1; total=0
        for (j=2;j<=9;j++) total+=$j
        idle=$5+$6
        if (i==0) { start[name]=total; idle0[name]=idle }
        else {
            d=total-prev[name]
            if (d>0) printf " %s=%.1f%%",name,100*(d-idle+prior[name])/d
        }
        prev[name]=total; prior[name]=idle; n++
    }
    close("/proc/stat")
    if (n!=3) exit 1
}
BEGIN {
    sample(0)
    for (i=1;i<=seconds;i++) {
        if (system("sleep 1")!=0) exit 1
        printf "%ds", i
        sample(i)
        print ""
        fflush()
    }
    printf "Ortalama"
    for (j=-1;j<=1;j++) {
        key=j<0 ? "cpu" : "cpu" j
        d=prev[key]-start[key]
        if (d>0) printf " %s=%.1f%%",key,100*(d-prior[key]+idle0[key])/d
    }
    print ""
}' </dev/null
snapshot
