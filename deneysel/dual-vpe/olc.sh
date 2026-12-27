#!/bin/sh
# Read-only on the router. No WAN addresses, credentials or MACs in the output.
set -eu
seconds=${1:-15}
case "$seconds" in ''|0*|*[!0-9]*|????*) exit 2;; esac
[ "$seconds" -le 300 ] || exit 2
printf 'Linux %s | online: ' "$(uname -r)"
cat /sys/devices/system/cpu/online
awk '/^(processor|core|VPE)[[:space:]]*:/ {print}' /proc/cpuinfo
for file in /sys/class/net/*/queues/rx-*/rps_cpus /sys/class/net/*/queues/tx-*/xps_cpus; do
    [ -r "$file" ] || continue
    short=${file#/sys/class/net/}
    mask=$(cat "$file" 2>/dev/null) || continue
    printf '%s %s\n' "$short" "$mask"
done

sample() {
    awk 'BEGIN{OFMT="%.0f"} /^cpu[0-9]+ / {print "cpu",$1,$2+$3+$4+$5+$6+$7+$8+$9,$5+$6,$8}' /proc/stat
    awk '/NET_RX:|NET_TX:/ {for(i=2;i<=NF;i++)print "soft",$1 "cpu" (i-2),$i}' /proc/softirqs
    awk 'NR==1 {n=NF; next}
         /^[ ]*[0-9]+:/ {for(i=1;i<=n;i++)print "irq",$1 $NF ":cpu" (i-1),$(i+1)}' /proc/interrupts
    awk 'BEGIN{OFMT="%.0f"} $1 ~ /^(eth[01]|wan|lan[123]|wlan[01]|phy[01]-ap[0-9]|pppoe-wan):$/ {
        print "rx",$1,$2; print "tx",$1,$10; print "drops",$1,$5+$13
    }' /proc/net/dev
}
printf 'Ölçüm süresi %s sn\n' "$seconds"
{ sample; sleep "$seconds"; echo BEGIN2; sample; } | awk '
    $1=="BEGIN2" {nextsample=1;next}
    {key=$1 " " $2}
    !nextsample {a[key]=$3; b[key]=$4; c[key]=$5; next}
    !(key in a) {next}
    {delta=$3-a[key]}
    delta<0 {print key,"counter reset";next}
    $1=="cpu" && delta>0 {
        printf "%s busy=%.1f%% softirq=%.1f%%\n",$2,100*(delta-$4+b[key])/delta,100*($5-c[key])/delta
        next
    }
    $1=="rx" || $1=="tx" {if(delta>0)printf "%s %.2f Mbit/s\n",key,delta*8/duration/1e6;next}
    $1!="cpu" && (delta>0 || $1=="soft") {print key,delta}
' duration="$seconds"
