#!/bin/sh
# Optional A/B measurement. Only the selected RX queue is touched, never UCI.
set -eu
die() { echo "$*" >&2; exit 1; }
[ "$#" -eq 2 ] || die "rps-test.sh eth0|wan|phy0-ap0|phy1-ap0 0|1|2|3"
case "$1" in eth0|wan|phy0-ap0|phy1-ap0) ;; *) die "Beklenmeyen aygıt" ;; esac
case "$2" in 0|1|2|3) ;; *) die "Geçersiz maske" ;; esac
[ "$(cat /tmp/sysinfo/board_name)" = tplink,vc220-g3u-v2 ] || die "Yanlış kart"
[ "$(cat /sys/devices/system/cpu/online)" = 0-1 ] || die "İki VPE çevrimiçi değil"
measure="$(dirname "$0")/olc.sh"
[ -r "$measure" ] || die "olc.sh bulunamadı"
queue="/sys/class/net/$1/queues/rx-0/rps_cpus"
[ -r "$queue" ] && [ -w "$queue" ] || die "RX kuyruğu erişilemiyor"
old=$(cat "$queue")
case "$old" in ''|*[!0-9a-fA-F,]*) die "Maske okunamadı" ;; esac
guard=/tmp/vc220-rps-test
mkdir "$guard" || die "Başka ölçüm olabilir"
changed=0
restore() {
    if [ "$changed" = 1 ]; then
        current=$(cat "$queue") || current=unknown
        case "$current" in
            "$old") ;;
            "$expected"|"$requested") printf '%s\n' "$old" > "$queue" || die "Maske geri alınamadı" ;;
            *) rmdir "$guard"; die "Dış değişiklik korundu, maske kontrol edilmeli" ;;
        esac
    fi
    rmdir "$guard"
    [ "$changed" = 1 ] || return 0
    [ "$(cat "$queue")" = "$old" ] || die "Geri alma doğrulanamadı"
    echo "Eski maske doğrulandı: $old"
}
trap restore EXIT
trap 'exit 1' INT HUP TERM
echo "A: $1 rx-0=$old"
sh "$measure" 15
[ "$(cat "$queue")" = "$old" ] || die "Maske başka bir süreç tarafından değişti"
requested=$2
expected=$(printf '%0*x' "${#old}" "$requested")
changed=1
printf '%s\n' "$requested" > "$queue"
actual=$(cat "$queue")
[ "$((0x$actual))" -eq "$2" ] || die "İstenen maske etkinleşmedi"
echo "B: $1 rx-0=$actual"
sh "$measure" 15
[ "$(cat "$queue")" = "$actual" ] || die "Ölçüm sırasında maske değişti"
