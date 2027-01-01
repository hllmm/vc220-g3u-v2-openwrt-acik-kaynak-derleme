#!/bin/sh
# Compare actual driver code before/after the station lifetime patch.
set -eu
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/mt7603" "$work/mt7615"
cp "$1"/mt7603/mac.c "$1"/mt7603/dma.c "$work/mt7603/"
cp "$1"/mt7615/main.c "$work/mt7615/"
sed -n '/^int __mt76_wcid_alloc(/,/^}/p' "$1/util.c" > "$work/alloc.h"
sed -n '/^static inline int mt76_wcid_alloc(/,/^}/p' "$1/util.h" >> "$work/alloc.h"
sed -n '/^mt76_wcid_mask_clear(/,/^}/p' "$1/util.h" |
    sed '1i static inline void' >> "$work/alloc.h"
sed -n '/^void mt76_txq_schedule_pending(/,/^}/p' "$1/tx.c" > "$work/pending.h"
for old in 0 1; do
    if [ "$old" = 1 ]; then
        patch -s --batch --fuzz=0 -R -d "$work" -p1 < \
            "$root/overlay/package/kernel/mt76/patches/911-mt76-bound-mt7603-poll-and-release-failed-wcid.patch"
    fi
    sed -n '/^void mt7603_mac_sta_poll(/,/^}/p' "$work/mt7603/mac.c" > "$work/path.h"
    sed -n '/^static int mt7603_poll_tx(/,/^}/p' "$work/mt7603/dma.c" >> "$work/path.h"
    sed -n '/^int mt7615_mac_sta_add(/,/^}/p' "$work/mt7615/main.c" >> "$work/path.h"
    ${CC:-cc} -std=gnu11 -Wall -Werror -O2 -DOLD="$old" -DLEGACY="${VC220_MT76_LEGACY:-0}" -I"$work" \
        "$root/tests/mt76_stations_host.c" -o "$work/test"
    "$work/test"
done
