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

sed -n '/^static bool mt76_dma_tx_read_idx(/,/^}/p' "$dir/dma.c" >> "$work/mt76_opt.h"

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

# Rebuild the pre-910 cleanup path on a disposable copy.
mkdir "$work/before"
cp "$dir/mt76.h" "$dir/tx.c" "$dir/dma.c" "$work/before/"
rx_patch=overlay/package/kernel/mt76/patches/918-mt7663-account-rx-descriptors.patch
rx_bounded=0
if patch -s -R --force --dry-run --fuzz=0 -d "$work/before" -p1 < "$rx_patch" >/dev/null; then
    patch -s -R --force --fuzz=0 -d "$work/before" -p1 < "$rx_patch"
    cp "$work/before/dma.c" "$work/previous-rx.c"
    rx_bounded=1
fi
if [ "${VC220_RX_BOUNDED:-$rx_bounded}" != "$rx_bounded" ]; then
    echo "Prepared MT7663 RX accounting differs from selected patches" >&2
    exit 1
fi
cursor_patch=overlay/package/kernel/mt76/patches/915-mt7663-validate-tx-dma-cursor.patch
if [ -f "$cursor_patch" ] &&
   patch -s -R --force --dry-run --fuzz=0 -d "$work/before" -p1 < "$cursor_patch" >/dev/null; then
    patch -s -R --force --fuzz=0 -d "$work/before" -p1 < "$cursor_patch"
fi
patch -s -R --batch --fuzz=0 -d "$work/before" -p1 \
    < overlay/package/kernel/mt76/patches/912-mt7603-bound-tx-cleanup.patch
sed -n '/^mt76_dma_tx_cleanup(/,/^}/p' "$work/before/dma.c" |
    sed '1i static void
        s/mt76_dma_tx_cleanup(/rc8_dma_tx_cleanup(/g' > "$work/before.h"
patch -s -R --batch --fuzz=0 -d "$work/before" -p1 \
    < overlay/package/kernel/mt76/patches/910-mt7663-bound-tx-cleanup-and-rx-work.patch
sed -n '/^mt76_dma_tx_cleanup(/,/^}/p' "$work/before/dma.c" |
    sed '1i static void
        s/mt76_dma_tx_cleanup(/before_dma_tx_cleanup(/g' >> "$work/before.h"
patch -s -R --batch --fuzz=0 -d "$work/before" -p1 \
    < overlay/package/kernel/mt76/patches/909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch
{
    sed -n '/^void mt76_queue_tx_complete(/,/^}/p' "$work/before/tx.c"
    sed -n '/^mt76_dma_tx_cleanup(/,/^}/p' "$work/before/dma.c" |
        sed '1i static void'
} | sed -e 's/mt76_queue_tx_complete(/orig_queue_tx_complete(/g' \
        -e 's/mt76_dma_tx_cleanup(/orig_dma_tx_cleanup(/g' >> "$work/before.h"

${CC:-cc} -std=gnu11 -Wall -Werror -O2 -I"$work" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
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
    struct mt76_queue_entry entry[512];
};

struct mt76_dev;
struct mt76_driver_ops {
    unsigned drv_flags;
    void (*tx_complete_skb)(struct mt76_dev *dev, struct mt76_queue_entry *e);
};

struct mt76_dev {
    const struct mt76_driver_ops *drv;
    void *dev;
    int tx_wait;
    bool mt7663;
    u16 chip;
};
#define is_mt7663(dev) ((dev)->mt7663)
#define mt76_chip(dev) ((dev)->chip)

static int q_lock_held, cleanup_lock_held, snapshot_lock;
static int q_locks, snapshot_locks, cleanup_locks, dma_idx_reads, sync_calls, kick_calls;
static int wake_calls, cleaned_idx_calls, npu_calls, put_txwi_calls, warn_calls;
static int skb_complete_calls, skb_seen_queued, skb_seen_tail;
static int hw_dma_idx, hw_dma_idx_next, inject_more_on_reread, inject_more_at_clean;
static int hw_cpu_idx_override = -1, publish_after_dma_read = -1;
static int more_batches, window, max_window, competitor;
static struct mt76_queue *active_q;
static struct sk_buff *refill_skb;

static void spin_lock_bh(int *l) {
    assert(!*l);
    *l = 1;
    if (active_q && l == &active_q->lock) { q_lock_held = 1; q_locks++; }
    if (active_q && l == &active_q->cleanup_lock) { cleanup_lock_held = 1; cleanup_locks++; }
}
static void spin_unlock_bh(int *l) {
    assert(*l);
    *l = 0;
    if (active_q && l == &active_q->lock) {
        q_lock_held = 0;
        if (snapshot_lock) {
            snapshot_lock = 0;
            snapshot_locks++;
            return;
        }
        if (more_batches && !active_q->queued) {
            assert(active_q->tail == hw_dma_idx);
            if (refill_skb)
                for (int i = 0; i < 32; i++)
                    active_q->entry[(hw_dma_idx + i) % active_q->ndesc].skb = refill_skb;
            active_q->queued = 32;
            hw_dma_idx = (hw_dma_idx + 32) % active_q->ndesc;
            more_batches--;
        }
    }
    if (active_q && l == &active_q->cleanup_lock) {
        cleanup_lock_held = 0;
        assert(!q_lock_held);
        if (window > max_window) max_window = window;
        window = 0;
        if (competitor) {
            assert(active_q->queued >= competitor);
            active_q->queued -= competitor;
            active_q->tail = (active_q->tail + competitor) % active_q->ndesc;
            competitor = 0;
        }
    }
}

static int Q_READ_dma_idx(struct mt76_queue *q) {
    assert(cleanup_lock_held);
    snapshot_lock = q_lock_held;
    dma_idx_reads++;
    if (inject_more_on_reread && dma_idx_reads == 2) {
        /* The second snapshot observes an earlier three-descriptor enqueue. */
        q->queued += 3;
        hw_dma_idx = hw_dma_idx_next;
        inject_more_on_reread = 0;
    }
    if (!q_lock_held && publish_after_dma_read >= 0)
        hw_cpu_idx_override = publish_after_dma_read;
    return hw_dma_idx;
}
static int __attribute__((unused)) Q_READ_cpu_idx(struct mt76_queue *q) {
    assert(cleanup_lock_held && q_lock_held && snapshot_lock);
    if (hw_cpu_idx_override >= 0)
        return hw_cpu_idx_override;
    return (q->tail + q->queued) % q->ndesc;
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
    window++;
    if (inject_more_at_clean && cleaned_idx_calls == inject_more_at_clean) {
        /* Simulate producer enqueueing 3 more descriptors on the other VPE while draining. */
        q->queued += 3;
        hw_dma_idx = hw_dma_idx_next;
        inject_more_at_clean = 0;
    }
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

static void __attribute__((unused, format(printf, 2, 3)))
dev_warn_ratelimited(void *dev, const char *fmt, ...) {
    (void)dev;
    assert(strstr(fmt, "invalid TX DMA cursor"));
    assert(!q_lock_held && !cleanup_lock_held);
    warn_calls++;
}

static void fake_tx_complete_skb(struct mt76_dev *dev, struct mt76_queue_entry *e) {
    (void)dev;
    assert(e->skb && cleanup_lock_held && !q_lock_held);
    skb_complete_calls++;
    skb_seen_queued = active_q->queued;
    skb_seen_tail = active_q->tail;
}

#include "mt76_opt.h"
#include "before.h"

static void reset_counters(void) {
    q_locks = snapshot_locks = cleanup_locks = dma_idx_reads = sync_calls = kick_calls = 0;
    wake_calls = cleaned_idx_calls = npu_calls = put_txwi_calls = warn_calls = 0;
    skb_complete_calls = skb_seen_queued = skb_seen_tail = 0;
    inject_more_on_reread = inject_more_at_clean = 0;
    hw_cpu_idx_override = publish_after_dma_read = -1;
    more_batches = window = max_window = competitor = 0;
}

static int test_mt7663_cursor(struct mt76_dev *dev) {
    static const struct {
        const char *name;
        int tail, queued, cursor, refresh;
        bool reread;
        int cleaned, pending, warnings, posted;
    } cases[] = {
        { "unchanged cursor",            9, 5,  9,  0, false, 0, 5, 0, -1 },
        { "valid partial wrap",         62, 5,  0,  0, false, 2, 3, 0, -1 },
        { "initial at ring size",        9, 5, 64,  0, false, 0, 5, 1, -1 },
        { "initial all bits set",        9, 5, -1,  0, false, 0, 5, 1, -1 },
        { "initial beyond pending",    62, 5,  4,  0, false, 0, 5, 1, -1 },
        { "initial beyond posted",     62, 5,  1,  0, false, 0, 5, 1,  0 },
        { "invalid producer cursor",     9, 5, 10,  0, false, 0, 5, 1, 64 },
        { "valid reread after refill",  62, 5,  0,  6, true,  8, 0, 0, -1 },
        { "refreshed at ring size",     62, 5,  0, 64, true,  2, 6, 1, -1 },
        { "refreshed beyond pending",  62, 5,  0,  7, true,  2, 6, 1, -1 },
        { "refreshed beyond posted",   62, 5,  0,  1, true,  2, 6, 1,  0 },
    };
    struct mt76_queue *saved_q = active_q;
    struct mt76_txwi_cache pending_txwi;
    struct mt76_queue q;
    int failed = 0;

    active_q = &q;
    for (unsigned int i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        const typeof(cases[0]) *c = &cases[i];
        int expected_tail = (c->tail + c->cleaned) % 64;

        reset_counters();
        q = (struct mt76_queue){ .ndesc = 64, .tail = c->tail, .queued = c->queued };
        if (c->pending)
            q.entry[expected_tail].txwi = &pending_txwi;
        hw_dma_idx = c->cursor;
        hw_dma_idx_next = c->refresh;
        hw_cpu_idx_override = c->posted;
        /* A producer tries to publish while a cursor is sampled. */
        if (strcmp(c->name, "initial beyond posted") == 0 ||
            strcmp(c->name, "refreshed beyond posted") == 0)
            publish_after_dma_read = 1;
        inject_more_on_reread = c->reread;
        mt76_dma_tx_cleanup(dev, &q, false);

        if (cleaned_idx_calls != c->cleaned || npu_calls != c->cleaned ||
            q.tail != expected_tail || q.queued != c->pending ||
            warn_calls != c->warnings || wake_calls != !c->pending ||
            (c->pending && q.entry[expected_tail].txwi != &pending_txwi)) {
            fprintf(stderr, "FAIL MT7663 %s: cleaned=%d/%d tail=%d/%d pending=%d/%d warnings=%d/%d\n",
                    c->name, cleaned_idx_calls, c->cleaned, q.tail,
                    expected_tail, q.queued, c->pending, warn_calls, c->warnings);
            failed = 1;
        }
        assert(!q_lock_held && !cleanup_lock_held && !sync_calls && !kick_calls);
    }
    active_q = saved_q;
    return failed;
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
    struct mt76_dev dev = { .drv = &ops_7663, .mt7663 = true };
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
    assert(cleanup_locks == 0 && q_locks == 0 && snapshot_locks == 0 && dma_idx_reads == 0 && wake_calls == 0);

    /* 3. 32-frame token burst (!entry.skb) wrapping across ring end -> 1 reclaim lock, no empty refresh */
    reset_counters();
    q.tail = 50; q.queued = 32; hw_dma_idx = (50 + 32) % 64; /* 18 */
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleanup_locks == 1 && (q_locks - snapshot_locks) == 1);
    assert(snapshot_locks == (getenv("VC220_MT76_LEGACY") ? 0 : 1));
    assert(dma_idx_reads == 1);
    assert(cleaned_idx_calls == 32 && npu_calls == 32);
    assert(q.tail == 18 && q.queued == 0 && wake_calls == 1);
    assert(!q_lock_held && !cleanup_lock_held);

    /* 4. 40-frame token burst -> 2 reclaim lock windows (32 + 8), no empty refresh */
    reset_counters();
    q.tail = 0; q.queued = 40; hw_dma_idx = 40;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleanup_locks == 1 && (q_locks - snapshot_locks) == 2);
    assert(snapshot_locks == (getenv("VC220_MT76_LEGACY") ? 0 : 1));
    assert(dma_idx_reads == 1);
    assert(cleaned_idx_calls == 40 && q.tail == 40 && q.queued == 0);

    /* 5. Mixed: 5 token frames, 1 skb frame, 4 token frames (with txwi free on mt7603) */
    reset_counters();
    dev.drv = &ops_7603;
    dev.chip = 0x7603;
    dev.mt7663 = false;
    q.tail = 60; q.queued = 10; hw_dma_idx = (60 + 10) % 64; /* 6 */
    q.entry[(60 + 5) % 64].skb = &skb; /* idx 1 */
    q.entry[(60 + 5) % 64].txwi = &txwi;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(skb_complete_calls == 1 && skb_seen_queued == 5 && skb_seen_tail == 1);
    assert(put_txwi_calls == 1 && q_locks == 3 && snapshot_locks == 0 && q.tail == 6 && q.queued == 0);

    /* 6. Concurrent producer adds 3 frames before dma_idx re-read */
    reset_counters();
    dev.drv = &ops_7663;
    dev.chip = 0x7663;
    dev.mt7663 = true;
    q.tail = 10; q.queued = 4; hw_dma_idx = 14; hw_dma_idx_next = 17;
    inject_more_at_clean = 2;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(cleaned_idx_calls == 7 && q.tail == 17 && q.queued == 0);
    assert((q_locks - snapshot_locks) == 1 && dma_idx_reads == 2);
    assert(snapshot_locks == (getenv("VC220_MT76_LEGACY") ? 0 : 2));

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

    /* MT7663: 512 entries per data ring. No token is recycled during the
     * simulated call. This compares lock windows, not execution time. */
    for (int batches = 1; batches <= 128; batches *= 2) {
        for (int patch = 908; patch <= 910; patch++) {
            bool old = patch < 910;
            reset_counters();
            q.ndesc = 512;
            q.tail = 496;
            q.queued = 32;
            hw_dma_idx = 16;
            more_batches = batches - 1;
            int calls = 0;
            do {
                int start = cleaned_idx_calls;
                if (patch == 908)
                    orig_dma_tx_cleanup(&dev, &q, false);
                else if (old)
                    before_dma_tx_cleanup(&dev, &q, false);
                else
                    mt76_dma_tx_cleanup(&dev, &q, false);
                assert(cleaned_idx_calls > start);
                assert(old || cleaned_idx_calls - start <= q.ndesc);
                assert(++calls <= 8);
            } while (q.queued);
            assert(!more_batches && !q.queued && !q_lock_held && !cleanup_lock_held);
            assert(cleaned_idx_calls == 32 * batches && npu_calls == cleaned_idx_calls);
            assert(q.tail == (496 + 32 * batches) % 512 && wake_calls == 1);
            assert(cleanup_locks == (old ? 1 : (batches + 1) / 2));
            assert((q_locks - snapshot_locks) == (patch == 908 ? 32 : 1) * batches);
            assert(max_window == (old ? batches * 32 : batches == 1 ? 32 : 64));
            assert(!skb_complete_calls && !put_txwi_calls);
            if (batches == 32 || batches == 128)
                printf("patch=%d descriptors=%d calls=%d max_per_lock=%d q_locks=%d snapshot_locks=%d\n",
                       patch, cleaned_idx_calls, calls, max_window, q_locks, snapshot_locks);
        }
    }

    /* Static backlog, wrap, no new IRQ. A second cleaner can advance tail. */
    for (int n = 1; n < 512; n++) {
        reset_counters();
        q.tail = 490; q.queued = n; hw_dma_idx = (490 + n) % 512;
        mt76_dma_tx_cleanup(&dev, &q, false);
        assert(!q.queued && q.tail == hw_dma_idx && cleaned_idx_calls == n);
        assert(max_window <= 64 && cleanup_locks == (n + 63) / 64);
    }
    reset_counters();
    q.tail = 480; q.queued = 177; hw_dma_idx = 115; competitor = 17;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(q.tail == 115 && q.queued == 30 && cleaned_idx_calls == 130);
    assert(max_window == 64 && !competitor);
    reset_counters();
    q.queued = 150;
    mt76_dma_tx_cleanup(&dev, &q, true);
    assert(!q.queued && max_window == 150 && sync_calls == 1 && kick_calls == 1);
    reset_counters();
    dev.mt7663 = false;
    dev.chip = 0x7628; /* Other chips retain the original cleanup path. */
    q.tail = 0; q.queued = hw_dma_idx = 200;
    mt76_dma_tx_cleanup(&dev, &q, false);
    assert(!q.queued && max_window == 200 && cleanup_locks == 1);
    /* MT7603 producer replenishes real skb entries across four wraps. */
    dev.chip = 0x7603;
    dev.drv = &ops_7603;
    refill_skb = &skb;
    for (int old = 1; old >= 0; old--) {
        reset_counters();
        q.ndesc = 256;
        q.tail = 0;
        q.queued = hw_dma_idx = 32;
        for (int i = 0; i < 32; i++)
            q.entry[i].skb = &skb;
        more_batches = 31;
        int calls = 0;
        while (q.queued) {
            assert(++calls <= 4);
            if (old)
                rc8_dma_tx_cleanup(&dev, &q, false);
            else
                mt76_dma_tx_cleanup(&dev, &q, false);
        }
        assert(calls == (old ? 1 : 4) && max_window == (old ? 1024 : 64));
        assert(!more_batches && !q.tail && skb_complete_calls == 1024);
        printf("mt7603 old=%d completed=%d calls=%d max_per_lock=%d\n",
               old, skb_complete_calls, calls, max_window);
    }
    puts("MT76 DMA wrap, bounded cleanup, concurrent cleaner and flush OK");
    if (!getenv("VC220_MT76_LEGACY")) {
        dev.mt7663 = true;
        dev.chip = 0x7663;
        dev.drv = &ops_7663;
        if (test_mt7663_cursor(&dev))
            return 1;
        puts("MT7663 valid and invalid DMA cursor handling OK");
    }
    return 0;
}
C
"$work/test"

# Compare the prepared RX loop with the same loop before patch 918.
test_rx() {
    sed -n '/^bool mt7615_rx_check(/,/^}/p' "$dir/mt7615/mac.c" > "$work/rx.h"
    sed -n '/^mt76_dma_rx_process(/,/^}/p' "$1" |
        sed '1i static int' >> "$work/rx.h"
    sed -n '/^int mt76_dma_rx_poll(/,/^}/p' "$1" >> "$work/rx.h"
    ${CC:-cc} -std=gnu11 -Wall -Werror -O2 -DCOUNT_ALL="$2" -I"$work" \
        -o "$work/rx" tests/mt7663_rx_host.c
    "$work/rx"
}
test_rx "$dir/dma.c" "$rx_bounded"
if [ "$rx_bounded" = 1 ]; then
    test_rx "$work/previous-rx.c" 0
fi
