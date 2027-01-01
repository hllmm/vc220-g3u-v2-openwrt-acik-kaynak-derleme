#!/bin/sh
# Run the real worker paths with a deterministic mac80211 queue and DMA model.
set -eu
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$1"/tx.c "$1"/mac80211.c "$1"/mt76.h "$work/"
for old in 0 1; do
    if [ "$old" = 1 ]; then
        patch -s --batch --fuzz=0 -R -d "$work" -p1 < \
            "$root/overlay/package/kernel/mt76/patches/917-mt7663-bound-tx-worker.patch"
    fi
    {
        sed -n '/^static inline bool mt76_limit_tx_work(/,/^}/p' "$work/mt76.h"
        sed -n '/^mt76_txq_stopped(/,/^void mt76_txq_schedule_pending(/{ /^void mt76_txq_schedule_pending(/!p; }' "$work/tx.c" |
            sed '1i static bool'
        sed -n '/^void mt76_tx_worker_run(/,/^}/p' "$work/tx.c"
        echo 'static int register_tail(struct mt76_dev *dev) {'
        echo 'struct mt76_phy *phy = &dev->phy; int ret;'
        sed -n '/^int mt76_register_device(/,/^}/p' "$work/mac80211.c" |
            sed -n '/ret = ieee80211_register_hw(hw);/,$p'
    } > "$work/worker.h"
    cc -std=gnu11 -O2 -Wall -Werror -DOLD="$old" -I"$work" \
        "$root/tests/mt7663_worker_host.c" -o "$work/check"
    timeout 5 "$work/check"
done
