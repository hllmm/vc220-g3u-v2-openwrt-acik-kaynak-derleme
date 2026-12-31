#!/bin/sh
# Reconstruct econet_ppe.{c,h} through patch 20, verify --fuzz=0, and
# exercise cache flush telemetry, timeout bypass, batched WHNAT flush, and
# RC.6 lockless RCU WHNAT ownership verification (kfree_rcu + zero spinlock).
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$work" <<'PY'
import pathlib, subprocess, sys

root = pathlib.Path('.')
work = pathlib.Path(sys.argv[1])
src = work / 'src'
src.mkdir()

def extract_file_patch(patch_path, targets):
    lines = patch_path.read_text(encoding='utf-8').splitlines(keepends=True)
    res, keep, i = [], False, 0
    while i < len(lines):
        line = lines[i]
        if line.startswith('diff ') or (
            line.startswith('--- ') and (i == 0 or not lines[i - 1].startswith(('diff ', 'index ')))
        ):
            hdr, j = [line], i + 1
            while j < len(lines) and not lines[j].startswith('@@'):
                hdr.append(lines[j])
                j += 1
            plus = [l for l in hdr if l.startswith('+++ ')]
            fname = plus[0].split()[1].split('/', 1)[1] if plus else ''
            keep = fname in targets
            if keep:
                res.extend(hdr)
            i = j
            continue
        if keep:
            res.append(line)
        i += 1
    return ''.join(res)

targets = {'econet_ppe.c', 'econet_ppe.h'}
patches = [
    '05-econet-eth-ppe-hwnat.patch',
    '06-econet-eth-dsa.patch',
    '07-econet-eth-ppe-check-ratelimit.patch',
    '09-econet-eth-whnat.patch',
    '11-econet-eth-ppe-cache-and-telemetry.patch',
    '12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch',
    '13-econet-eth-rc6-dual-band-whnat.patch',
    '16-econet-eth-whnat-direct-tx.patch',
    '17-econet-eth-whnat-hotpath-opt.patch',
    '18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch',
    '19-econet-eth-ipv6-whnat-actdp-and-stats.patch',
    '20-econet-eth-whnat-ipv6-guard.patch',
]
for pname in patches:
    sub = extract_file_patch(root / 'overlay/package/kernel/econet-eth/patches' / pname, targets)
    if sub.strip():
        subprocess.run(['patch', '-p1', '--batch', '--fuzz=0'], cwd=src, input=sub, text=True, check=True)

c_text = (src / 'econet_ppe.c').read_text(encoding='utf-8')
h_text = (src / 'econet_ppe.h').read_text(encoding='utf-8')
def grab(text, start_marker, end_marker):
    s = text.index(start_marker)
    e = text.index(end_marker, s)
    return text[s:e]

snippet = '\n'.join([
    grab(h_text, 'static inline bool en75_whnat_match_down(', 'static inline void en75_whnat_stats_commit('),
    grab(c_text, 'static void en75_ppe_cache_clear_all(', 'static u16 en75_foe_sw_bucket('),
    grab(c_text, 'static bool en75_ppe_clear_hw_locked(', 'static inline u32 en75_ppe_pack_check('),
    grab(c_text, 'bool en75_whnat_lookup(', '/* Mangle (NAT/MAC'),
    grab(c_text, 'static bool en75_ppe_remove_flow(', 'static int en75_ppe_flow_stats('),
])
(work / 'ppe_rc6.h').write_text(snippet, encoding='utf-8')
PY

${CC:-cc} -std=gnu11 -Wall -Werror -I"$work" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef struct { int v; } atomic_t;
typedef int spinlock_t;
typedef int mutex_t;
struct rcu_head { int dummy; };

#define EN75_PPE_ENTRIES 16
#define EN75_PPE_SW_BUCKETS 4
#define EN75_PPE_CAH_CTRL_751221 0x334
#define EN75_PPE_CAH_CTRL_EN 1U
#define EN75_PPE_CAH_CMD 0x320
#define EN75_PPE_CAH_CMD_REQ (1U << 8)
#define EN75_PPE_CAH_CMD_CLEAR_ALL 0x4100U
#define EN75_FOE_IB1_STATE (3U << 28)
#define EN75_FOE_STATE_INVALID 0U
#define EN75_FOE_STATE_BIND 2U
#define ENOENT 2

#define FIELD_PREP(mask, val) (((u32)(val) << 28) & (mask))
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define likely(x) (x)
#define unlikely(x) (x)
#define dma_wmb() ((void)0)
#define ether_addr_equal(a, b) (!memcmp((a), (b), 6))
#define lockdep_assert_held(m) ((void)(m))
#define lockdep_is_held(l) (lock_depth > 0)

static int rcu_depth = 0;
static int rcu_read_calls = 0;
static int kfree_rcu_calls = 0;
static int spinlock_calls = 0;
static int lock_depth = 0;

static void rcu_read_lock(void) { rcu_depth++; rcu_read_calls++; }
static void rcu_read_unlock(void) { assert(rcu_depth > 0); rcu_depth--; }
#define rcu_dereference(p) (assert(rcu_depth > 0), (p))
#define rcu_dereference_protected(p, c) (assert(c), (p))
#define RCU_INIT_POINTER(p, v) ((p) = (v))
#define kfree_rcu(ptr, field) do { (void)(ptr)->field; ++kfree_rcu_calls; free(ptr); } while (0)

static u64 fake_time_ns = 1000;
static u64 fake_step_ns = 750;
static u64 ktime_get_ns(void) {
    u64 now = fake_time_ns;
    fake_time_ns += fake_step_ns;
    return now;
}

static u32 reg_cah_ctrl = EN75_PPE_CAH_CTRL_EN;
static u32 reg_cah_cmd = 0;
static int force_timeout = 0;
static int warn_count = 0;
static int hw_flush_calls = 0;

struct en75_ppe;
static u32 ppe_r32(struct en75_ppe *ppe, u32 reg) {
    (void)ppe;
    return reg == EN75_PPE_CAH_CTRL_751221 ? reg_cah_ctrl : reg_cah_cmd;
}
static void ppe_w32(struct en75_ppe *ppe, u32 reg, u32 val) {
    (void)ppe;
    if (reg == EN75_PPE_CAH_CTRL_751221) reg_cah_ctrl = val;
    if (reg == EN75_PPE_CAH_CMD) {
        reg_cah_cmd = val;
        hw_flush_calls++;
    }
}
static void ppe_m32(struct en75_ppe *ppe, u32 reg, u32 mask, u32 set) {
    u32 v = ppe_r32(ppe, reg);
    ppe_w32(ppe, reg, (v & ~mask) | set);
}
#define readl_poll_timeout_atomic(addr, val, cond, sleep_us, timeout_us) \
    ((void)(addr), (val) = force_timeout ? EN75_PPE_CAH_CMD_REQ : 0, (cond) ? 0 : -ETIMEDOUT)
#define dev_warn_ratelimited(dev, fmt, ...) ((void)(dev), (void)(fmt), ++warn_count)

static void spin_lock_bh(spinlock_t *l) { (void)l; spinlock_calls++; lock_depth++; }
static void spin_unlock_bh(spinlock_t *l) { (void)l; assert(lock_depth > 0); lock_depth--; }

struct hlist_node { struct hlist_node *next, **pprev; };
struct hlist_head { struct hlist_node *first; };
static void hlist_add_head(struct hlist_node *n, struct hlist_head *h) {
    n->next = h->first;
    if (h->first) h->first->pprev = &n->next;
    h->first = n;
    n->pprev = &h->first;
}
static void hlist_del_rcu(struct hlist_node *n) {
    if (n->next) n->next->pprev = n->pprev;
    *n->pprev = n->next;
}
#define hlist_for_each_entry_rcu(pos, head, member) \
    for ((pos) = (assert(rcu_depth > 0), (head)->first) ? (struct en75_flow_entry *)((char *)(head)->first - __builtin_offsetof(struct en75_flow_entry, member)) : NULL; \
         (pos); \
         (pos) = (pos)->member.next ? (struct en75_flow_entry *)((char *)(pos)->member.next - __builtin_offsetof(struct en75_flow_entry, member)) : NULL)
#define hlist_for_each_entry_safe(pos, n, head, member) \
    for ((pos) = (head)->first ? (struct en75_flow_entry *)((char *)(head)->first - __builtin_offsetof(struct en75_flow_entry, member)) : NULL; \
         (pos) && ((n) = (pos)->member.next, 1); \
         (pos) = (n) ? (struct en75_flow_entry *)((char *)(n) - __builtin_offsetof(struct en75_flow_entry, member)) : NULL)

enum en75_whnat_dir { EN75_WIRED, EN75_WIFI_UP, EN75_WIFI_DOWN };
struct en75_foe_entry {
    u32 ib1;
    struct {
        struct { u32 sip, dip; u16 sport, dport; } orig;
        struct { u16 vlan1; u8 dmac[6]; } l2;
    } ipv4;
};
struct en75_flow_entry {
    struct hlist_node bucket_node;
    u8 dir;
    u8 whnat_slot;
    u16 whnat_vid;
    u8 whnat_dmac[6];
    u16 sw_bucket;
    u16 hw_hash;
    unsigned long cookie;
    int node;
    struct en75_foe_entry data;
    struct rcu_head rcu;
};
_Static_assert(__builtin_offsetof(struct en75_flow_entry, whnat_dmac) + 6 <= 32, "single cache line");
struct en75_ppe_stats {
    u64 flow_del, cache_flush, cache_flush_timeout, cache_flush_batched;
    u64 cache_flush_ns_total, cache_flush_ns_max;
};
struct en75_whnat { u32 down_flows, up_flows; atomic_t lock_contended; };
static u16 en75_foe_sw_bucket(const struct en75_foe_entry *e) { return e->ipv4.orig.sport & (EN75_PPE_SW_BUCKETS - 1); }
static bool en75_foe_tuple_match(const struct en75_foe_entry *a, const struct en75_foe_entry *b) {
    return a->ipv4.orig.sip == b->ipv4.orig.sip && a->ipv4.orig.dip == b->ipv4.orig.dip &&
           a->ipv4.orig.sport == b->ipv4.orig.sport && a->ipv4.orig.dport == b->ipv4.orig.dport;
}
struct en75_ppe {
    void *dev;
    u8 *ppe_base;
    struct en75_foe_entry foe_table[EN75_PPE_ENTRIES];
    struct en75_flow_entry *owner[EN75_PPE_ENTRIES];
    u32 active_flows;
    int flow_table;
    struct hlist_head sw_buckets[EN75_PPE_SW_BUCKETS];
    spinlock_t lock;
    mutex_t tc_lock;
    struct en75_whnat wifi;
    struct en75_ppe_stats stats;
};
struct flow_cls_offload { unsigned long cookie; };
static int en75_flow_ht_params;
static struct en75_flow_entry *lookup_result = NULL;
#define rhashtable_remove_fast(t, n, p) ((void)(t), (void)(n), (void)(p))
#define rhashtable_lookup_fast(t, k, p) ((void)(t), (void)(k), (void)(p), lookup_result)

#include "ppe_rc6.h"

int main(void) {
    u8 fake_base[0x400] = {0};
    struct en75_ppe ppe = { .ppe_base = fake_base };
    u8 mac_ok[6] = {0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x01};
    u8 mac_bad[6] = {0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x02};

    /* 1. Lockless RCU en75_whnat_match_down + en75_whnat_lookup: ZERO spinlocks */
    struct en75_flow_entry *e0 = calloc(1, sizeof(*e0));
    e0->dir = EN75_WIFI_DOWN;
    e0->whnat_slot = 0;
    e0->hw_hash = 3;
    e0->whnat_vid = 0xe02;
    memcpy(e0->whnat_dmac, mac_ok, 6);
    e0->data.ipv4.orig.sip = 0x0a000001;
    e0->data.ipv4.orig.dip = 0x0a000002;
    e0->data.ipv4.orig.sport = 443;
    e0->data.ipv4.orig.dport = 54321;
    ppe.owner[3] = e0;
    ppe.foe_table[3].ib1 = FIELD_PREP(EN75_FOE_IB1_STATE, EN75_FOE_STATE_BIND);
    hlist_add_head(&e0->bucket_node, &ppe.sw_buckets[en75_foe_sw_bucket(&e0->data)]);
    ppe.active_flows = 1;
    ppe.wifi.down_flows = 1;

    assert(en75_whnat_match_down(&ppe, 3, mac_ok, 0xe02));
    assert(!en75_whnat_match_down(&ppe, 3, mac_ok, 0xe03)); /* wrong band VID rejected */
    assert(!en75_whnat_match_down(&ppe, 3, mac_bad, 0xe02));
    assert(!en75_whnat_match_down(&ppe, EN75_PPE_ENTRIES, mac_ok, 0xe02));
    assert(en75_whnat_lookup(&ppe, &e0->data, EN75_WIFI_DOWN));
    assert(!en75_whnat_lookup(&ppe, &e0->data, EN75_WIFI_UP));
    assert(spinlock_calls == 0);
    assert(rcu_read_calls == 5 && rcu_depth == 0);

    /* 2. Per-slot flush isolates slot 0 from slot 1, then full flush clears slot 1 */
    struct en75_flow_entry *e1 = calloc(1, sizeof(*e1));
    e1->dir = EN75_WIFI_DOWN;
    e1->whnat_slot = 0;
    e1->hw_hash = 4;
    ppe.owner[4] = e1;
    ppe.foe_table[4].ib1 = FIELD_PREP(EN75_FOE_IB1_STATE, EN75_FOE_STATE_BIND);
    hlist_add_head(&e1->bucket_node, &ppe.sw_buckets[1]);
    ppe.active_flows++;
    ppe.wifi.down_flows++;

    struct en75_flow_entry *e2 = calloc(1, sizeof(*e2));
    e2->dir = EN75_WIFI_DOWN;
    e2->whnat_slot = 1;
    e2->hw_hash = 5;
    e2->whnat_vid = 0xe03;
    memcpy(e2->whnat_dmac, mac_ok, 6);
    ppe.owner[5] = e2;
    ppe.foe_table[5].ib1 = FIELD_PREP(EN75_FOE_IB1_STATE, EN75_FOE_STATE_BIND);
    hlist_add_head(&e2->bucket_node, &ppe.sw_buckets[2]);
    ppe.active_flows++;
    ppe.wifi.down_flows++;

    struct en75_flow_entry *wired = calloc(1, sizeof(*wired));
    wired->dir = EN75_WIRED;
    wired->hw_hash = 8;
    ppe.owner[8] = wired;
    ppe.foe_table[8].ib1 = FIELD_PREP(EN75_FOE_IB1_STATE, EN75_FOE_STATE_BIND);
    hlist_add_head(&wired->bucket_node, &ppe.sw_buckets[3]);
    ppe.active_flows++;

    fake_step_ns = 1200;
    en75_whnat_flush_slot(&ppe, 0);
    assert(hw_flush_calls == 1 && kfree_rcu_calls == 2);
    assert(ppe.wifi.down_flows == 1);
    assert(!ppe.owner[3] && !ppe.owner[4] && ppe.owner[5] == e2 && ppe.owner[8] == wired);
    assert(en75_whnat_match_down(&ppe, 5, mac_ok, 0xe03)); /* slot 1 unaffected! */
    assert(ppe.stats.cache_flush_batched == 1);

    en75_whnat_flush(&ppe);
    assert(hw_flush_calls == 2 && kfree_rcu_calls == 3);
    assert(ppe.wifi.down_flows == 0);
    assert(ppe.stats.cache_flush == 2);
    assert(ppe.stats.cache_flush_batched == 1);
    assert(ppe.stats.cache_flush_timeout == 0);
    assert(ppe.stats.cache_flush_ns_total == 2400);
    assert(ppe.stats.cache_flush_ns_max == 1200);
    assert(ppe.stats.flow_del == 3 && ppe.active_flows == 1);
    assert(!ppe.owner[5] && ppe.owner[8] == wired);
    assert(!en75_whnat_match_down(&ppe, 3, mac_ok, 0xe02));
    assert(lock_depth == 0 && rcu_depth == 0);

    /* 3. Single destroy with cache flush timeout -> kfree_rcu + cache bypassed */
    force_timeout = 1;
    fake_step_ns = 505000;
    lookup_result = wired;
    struct flow_cls_offload f = { .cookie = 42 };
    assert(en75_ppe_flow_destroy(&ppe, &f) == 0);
    assert(kfree_rcu_calls == 4);
    assert(ppe.stats.cache_flush == 2);
    assert(ppe.stats.cache_flush_timeout == 1);
    assert(ppe.stats.cache_flush_ns_max == 505000);
    assert(ppe.stats.cache_flush_ns_total == 507400);
    assert(warn_count == 1);
    assert(!(reg_cah_ctrl & EN75_PPE_CAH_CTRL_EN));
    assert(ppe.active_flows == 0 && !ppe.owner[8] && lock_depth == 0);

    /* 4. Subsequent cache_clear_all is a no-op while cache is bypassed */
    en75_ppe_cache_clear_all(&ppe);
    assert(hw_flush_calls == 3 && ppe.stats.cache_flush_timeout == 1);
    return 0;
}
C
"$work/test"
echo "RC.6 RCU lockless WHNAT, kfree_rcu, cache flush telemetry, timeout bypass and batch flush OK"
