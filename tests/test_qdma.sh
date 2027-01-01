#!/bin/sh
# Exercise the actual patched QDMA producer, completion poll and RX poll.
# Argument: path to the prepared driver (or OpenWrt's downloaded source).
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 driver-dir|econet-eth-*.tar.zst" >&2; exit 2; }
input=$(realpath "$1")
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [ -d "$input" ]; then
    dir=$input
else
    echo "b0136345b176f714e28397b8feba372234e9c87fb33879db2e413fb22c1c09c4  $input" | sha256sum -c -
    dir=$work/driver
    mkdir "$dir"
    tar --zstd --strip-components=1 -xf "$input" -C "$dir"
    for file in overlay/package/kernel/econet-eth/patches/*.patch; do
        patch -s -d "$dir" -p1 --batch --fuzz=0 < "$file"
    done
fi
if grep -qE 'netdev_tx_(sent|completed)_queue' "$dir/econet_port.c"; then
    echo "Unexpected BQL accounting outside QDMA" >&2
    exit 1
fi
sed -n '
/^#define EN75_RX_HEADROOM/,/^#define EN75_RX_ALIGN/p
/^static inline u32 en75_ring_next(/,/^}/p
/^static inline bool en75_rx_cursor_valid(/,/^}/p
/^static int en75_qdma_rx_napi_poll(/,/^}/p
/^struct en75_bql {/,/^bool en75_whnat_qdma_ready(/{ /^bool en75_whnat_qdma_ready(/!p; }
' "$dir/econet_qdma.c" > "$work/path.h"
cc -std=gnu11 -Wall -Werror -O2 -I"$work" -o "$work/test" tests/qdma_host.c
"$work/test"
echo 'QDMA RX poll, BQL and descriptor accounting OK'

# Use the actual setters and the registry sections of probe/teardown. A failed
# probe must never publish its queues, and teardown must unpublish before del.
sed -n '
/^static void en75_qdma_apply_defer_locked(/,/^}/p
/^static int en75_set_rx_defer_irqs(/,/^}/p
/^static int en75_set_rx_defer_ns(/,/^}/p
' "$dir/econet_qdma.c" > "$work/defer.h"
sed -n '/^struct en75_qdma \*en75_qdma_new(/,/^}/p' "$dir/econet_qdma.c" |
    sed -n '/return ERR_PTR(err);/,$p' |
    sed -n '/mutex_lock(&en75_qdma_list_lock)/,/mutex_unlock(&en75_qdma_list_lock)/p' > "$work/publish.h"
sed -n '/^static int en75_qdma_destroy_locked(/,/en75_qdma_destroy_rxq_locked(q);/p' "$dir/econet_qdma.c" |
    sed -n '/mutex_lock(&en75_qdma_list_lock)/,/mutex_unlock(&en75_qdma_list_lock)/p' > "$work/unpublish.h"
test -s "$work/publish.h" && test -s "$work/unpublish.h" || {
    echo "QDMA registry does not bracket the lifetime of initialized queues" >&2
    exit 1
}
cc -std=gnu11 -Wall -Werror -O2 -I"$work" -o "$work/defer" tests/qdma_defer_host.c
"$work/defer"
