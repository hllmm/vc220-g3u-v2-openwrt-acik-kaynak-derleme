#!/bin/sh
# Exercise the actual patched mt76 MIPS DMA fast-path and batched TX cleanup.
# Argument: path to the prepared mt76 build directory or mt76-*.tar.zst tarball.
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 mt76-dir|mt76-*.tar.zst" >&2; exit 2; }
input=$(realpath "$1")
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -d "$input" ]; then
    dir=$input
else
    dir=$work/mt76
    mkdir "$dir"
    tar --zstd --strip-components=1 -xf "$input" -C "$dir"
    for file in overlay/package/kernel/mt76/patches/*.patch; do
        patch -s -d "$dir" -p1 --batch --fuzz=0 < "$file"
    done
fi

if grep -qE '%[[:space:]]*q->ndesc' "$dir/dma.c" "$dir/tx.c"; then
    echo "Unexpected runtime modulo (% q->ndesc) left in mt76 dma.c/tx.c" >&2
    exit 1
fi

sed -n '
/^static inline int mt76_dma_next_idx(/,/^}/p
' "$dir/mt76.h" > "$work/mt76_opt.h"

sed -n '
/^void mt76_queue_tx_complete(/,/^}/p
' "$dir/tx.c" >> "$work/mt76_opt.h"

sed -n '
/^static void$/{
    N
    /^static void\nmt76_dma_tx_cleanup_commit(/{
        :c
        p
        /^}/b
        n
        bc
    }
    /^static void\nmt76_dma_tx_cleanup(/{
        :d
        p
        /^}/b
        n
        bd
    }
}
' "$dir/dma.c" >> "$work/mt76_opt.h"

${CC:-cc} -std=gnu11 -Wall -Werror -O2 -I"$work" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint16_t u16;
typedef uint32_t u32;
#define likely(x) (x)
#define unlikely(x) (x)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define MT_DRV_TXWI_NO_FREE (1U << 0)

struct sk_buff { int id; };
struct mt76_txwi_cache { int id; };
struct mt76_queue_entry {
    struct sk_buff *skb;
    struct mt76_txwi_cache *txwi;
};

struct mt76_queue {
    int ndesc, queued, head, tail;
    int lock, cleanup_lock;
    struct mt76_queue_entry entry[64];
};

struct mt76_dev;
struct mt76_driver_ops {
    unsigned drv_flags;
    void (*tx_complete_skb)(struct mt76_dev *dev, struct mt76_queue_entry *e);
};

struct mt76_dev {
    const struct mt76_driver_ops *drv;
    int tx_wait;
};

static int q_lock_held, cleanup_lock_held;
static int q_locks, cleanup_locks, dma_idx_reads, sync_calls, kick_calls;
static int wake_calls, cleaned_idx_calls, npu_calls, put_txwi_calls;
static int skb_complete_calls, skb_seen_queued, skb_seen_tail;
static int hw_dma_idx, hw_dma_idx_next, inject_more_on_reread;
static struct mt76_queue *active_q;

static void spin_lock_bh(int *l) {
    assert(!*l);
    *l = 1;
    if (active_q && l == &active_q->lock) { q_lock_held = 1; q_locks++; }
    if (active_q && l == &active_q->cleanup_lock) { cleanup_lock_held = 1; cleanup_locks++; }
}
static void spin_unlock_bh(int *l) {
    assert(*l);
    *l = 0;
    if (active_q && l == &active_q->lock) q_lock_held = 0;
    if (active_q && l == &active_q->cleanup_lock) cleanup_lock_held = 0;
}

static int Q_READ_dma_idx(struct mt76_queue *q) {
    assert(cleanup_lock_held && !q_lock_held);
    dma_idx_reads++;
    if (inject_more_on_reread && dma_idx_reads == 2) {
        /* Simulate producer adding 3 more descriptors on the other VPE */
        q->queued += 3;
        hw_dma_idx = hw_dma_idx_next;
        inject_more_on_reread = 0;
    }
    return hw_dma_idx;
}
#define Q_READ(q, field) Q_READ_##field(q)

static void mt76_dma_tx_cleanup_idx(struct mt76_dev *dev, struct mt76_queue *q,
                                    int idx, struct mt76_queue_entry *e) {
    (void)dev;
    assert(cleanup_lock_held && !q_lock_held);
    assert(idx >= 0 && idx < q->ndesc);
    *e = q->entry[idx];
    memset(&q->entry[idx], 0, sizeof(*e));
    cleaned_idx_calls++;
}
static void mt76_npu_txdesc_cleanup(struct mt76_queue *q, int idx) {
    (void)q; (void)idx;
    npu_calls++;
}
static void mt76_put_txwi(struct mt76_dev *dev, struct mt76_txwi_cache *t) {
    (void)dev; (void)t;
    put_txwi_calls++;
}
static void mt76_dma_sync_idx(struct mt76_dev *dev, struct mt76_queue *q) {
    (void)dev; (void)q;
    assert(q_lock_held);
    sync_calls++;
}
static void mt76_dma_kick_queue(struct mt76_dev *dev, struct mt76_queue *q) {
    (void)dev; (void)q;
    assert(q_lock_held);
    kick_calls++;
}
static void wake_up(int *wq) { (*wq)++; wake_calls++; }

static void fake_tx_complete_skb(struct mt76_dev *dev, struct mt76_queue_entry *e) {
    (void)dev;
    assert(e->skb && cleanup_lock_held && !q_lock_held);
    skb_complete_calls++;
    skb_seen_queued = active_q->queued;
    skb_seen_tail = active_q->tail;
}

#include "mt76_opt.h"

static void reset_counters(void) {
    q_locks = cleanup_locks = dma_idx_reads = sync_calls = kick_calls = 0;
    wake_calls = cleaned_idx_calls = npu_calls = put_txwi_calls = 0;
    skb_complete_calls = skb_seen_queued = skb_seen_tail = 0;
    inject_more_on_reread = 0;
}

int main(void) {
    struct mt76_driver_ops ops_7663 = {
        .drv_flags = MT_DRV_TXWI_NO_FREE,
        .tx_complete_skb = fake_tx_complete_skb,
    };
    struct mt76_driver_ops ops_7603 = {
        .drv_flags = 0,
        .tx_complete_skb = fake_tx_complete_skb,
    };
    struct mt76_dev dev = { .drv = &ops_7663 };
    struct mt76_queue q = { .ndesc = 64 };
    struct sk_buff skb = { .id = 7 };
    struct mt76_txwi_cache txwi = { .id = 3 };
    active_q = &q;

    /* 1. mt76_dma_next_idx wraparound (power-of-2 & non-power-of-2) */
    assert(mt76_dma_next_idx(0, 64) == 1);
    assert(mt76_dma_next_idx(62, 64) == 63);
    assert(mt76_dma_next_idx(63, 64) == 0);
    assert(mt76_dma_next_idx(98, 100) == 99);
    assert(mt76_dma_next_idx(99, 100) == 0);

    /* 2. Empty TX queue (!flush && queued==0) skips lock + PCIe dma_idx read */
    reset_counters();
    q.queued = 0; q.tail = 5;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleanup_locks == 0 && q_locks == 0 && dma_idx_reads == 0 && wake_calls == 0);

    /* 3. 32-frame token burst (!entry.skb) wrapping across ring end -> 1 q->lock */
    reset_counters();
    q.tail = 50; q.queued = 32; hw_dma_idx = (50 + 32) % 64; /* 18 */
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleanup_locks == 1 && q_locks == 1);
    assert(cleaned_idx_calls == 32 && npu_calls == 32);
    assert(q.tail == 18 && q.queued == 0 && wake_calls == 1);
    assert(!q_lock_held && !cleanup_lock_held);

    /* 4. 40-frame token burst -> 2 q->lock windows (32 + 8) */
    reset_counters();
    q.tail = 0; q.queued = 40; hw_dma_idx = 40;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleanup_locks == 1 && q_locks == 2);
    assert(cleaned_idx_calls == 40 && q.tail == 40 && q.queued == 0);

    /* 5. Mixed: 5 token frames, 1 skb frame, 4 token frames (with txwi free on mt7603) */
    reset_counters();
    dev.drv = &ops_7603;
    q.tail = 60; q.queued = 10; hw_dma_idx = (60 + 10) % 64; /* 6 */
    q.entry[(60 + 5) % 64].skb = &skb; /* idx 1 */
    q.entry[(60 + 5) % 64].txwi = &txwi;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(skb_complete_calls == 1 && skb_seen_queued == 5 && skb_seen_tail == 1);
    assert(put_txwi_calls == 1 && q_locks == 3 && q.tail == 6 && q.queued == 0);

    /* 6. Concurrent producer adds 3 frames before dma_idx re-read */
    reset_counters();
    dev.drv = &ops_7663;
    q.tail = 10; q.queued = 4; hw_dma_idx = 14; hw_dma_idx_next = 17;
    inject_more_on_reread = 1;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleaned_idx_calls == 7 && q.tail == 17 && q.queued == 0 && q_locks == 1);

    /* 7. flush=true runs sync + kick even when queue is empty */
    reset_counters();
    q.queued = 0; q.tail = 17;
    mt76_dma_tx_cleanup(&dev, &q, true);
    assert(cleanup_locks == 1 && q_locks == 1 && sync_calls == 1 && kick_calls == 1 && wake_calls == 1);

    /* 8. flush=true drains remaining frames cleanly */
    reset_counters();
    q.queued = 6; q.tail = 62;
    mt76_dma_tx_cleanup(&dev, &q, true);
    assert(cleaned_idx_calls == 6 && q.tail == 4 && q.queued == 0);
    assert(sync_calls == 1 && kick_calls == 1 && dma_idx_reads == 0);

    puts("MT76 MIPS DMA next_idx, idle-queue MMIO skip, batched TX cleanup and flush OK");
    return 0;
}
C
"$work/test"
