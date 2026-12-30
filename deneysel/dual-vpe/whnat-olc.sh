#!/bin/sh
# Read-only. Run on the VC220 while a Wi-Fi client generates routed traffic.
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
    if [ -r /var/run/vc220-whnat.state ]; then
        printf 'WHNAT servis durumu = %s (yeniden=%s hata=%s)\n' \
            "$(cat /var/run/vc220-whnat.state 2>/dev/null || echo '-')" \
            "$(cat /var/run/vc220-whnat.reconnects 2>/dev/null || echo 0)" \
            "$(cat /var/run/vc220-whnat.last_error 2>/dev/null || echo '-')"
    fi
    awk '/^(whnat_|check_skip|bind_ok|bind_miss|active_flows|cache_flush)/ {print}' "$ppe/stats"
    awk -v ip="$ip" '/ BND IPv4-/ {
        split($4,a,":"); split($6,b,"->"); split(b[2],c,":")
        if ($NF=="whnat=up" && a[1]==ip) up++
        if ($NF=="whnat=down" && c[1]==ip) down++
    } END {printf "İstemci BND  indirme=%d gönderme=%d\n",down,up}' "$ppe/entries"
    awk '/(phy[01]-ap[0-9]|wlan[0-9]|wan|eth[01]):/ {
        print $1,"rx_bytes=" $2,"rx_drop=" $5,"tx_bytes=" $10,"tx_drop=" $13
    }' /proc/net/dev
    awk '/^[[:space:]]*(NET_RX|NET_TX):/ {print "softirq", $1, "cpu0=" $2, "cpu1=" $3}' /proc/softirqs 2>/dev/null || true
    awk '
    function hex(s,  i, c, v) {
        v = 0; s = tolower(s)
        for (i = 1; i <= length(s); i++) {
            c = index("0123456789abcdef", substr(s, i, 1)) - 1
            if (c >= 0) v = v * 16 + c
        }
        return v
    }
    {
        printf "softnet cpu%d processed=%d dropped=%d time_squeeze=%d rps=%d\n",
            NR-1, hex($1), hex($2), hex($3), hex($10)
    }' /proc/net/softnet_stat 2>/dev/null || true
    for dev in eth0 eth1 phy0-ap0 phy1-ap0; do
        rps="/sys/class/net/$dev/queues/rx-0/rps_cpus"
        [ -r "$rps" ] && printf 'rps %s=%s\n' "$dev" "$(cat "$rps")"
    done
    if [ -r /sys/module/econet_eth/parameters/rx_defer_irqs ]; then
        printf 'napi_defer irqs=%s ns=%s\n' \
            "$(cat /sys/module/econet_eth/parameters/rx_defer_irqs)" \
            "$(cat /sys/module/econet_eth/parameters/rx_defer_ns 2>/dev/null || echo 0)"
    fi
    for dev in eth0 eth1; do
        bql="/sys/class/net/$dev/queues/tx-0/byte_queue_limits"
        if [ -r "$bql/limit" ]; then
            printf 'bql %s limit=%s min=%s inflight=%s\n' \
                "$dev" "$(cat "$bql/limit")" "$(cat "$bql/limit_min")" "$(cat "$bql/inflight")"
        fi
        if [ -x /sbin/tc ]; then
            q="$(/sbin/tc qdisc show dev "$dev" root 2>/dev/null | awk 'NR==1 {print $2}')"
            [ -n "$q" ] && printf 'qdisc %s=%s\n' "$dev" "$q"
        fi
    done
    for phy in /sys/kernel/debug/ieee80211/phy*; do
        [ -d "$phy/mt76" ] || continue
        name="${phy##*/}"
        if [ -r "$phy/mt76/reset" ]; then
            printf 'wifi_reset %s:\n' "$name"
            cat "$phy/mt76/reset"
        fi
        if [ -r "$phy/mt76/tx_hang_reset" ]; then
            printf 'wifi_tx_hang_reset %s=%s\n' "$name" "$(cat "$phy/mt76/tx_hang_reset")"
        fi
        if [ -r "$phy/mt76/xmit-queues" ]; then
            printf 'wifi_xmit_queues %s:\n' "$name"
            awk 'NR<=6 {print "  " $0}' "$phy/mt76/xmit-queues"
        fi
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
