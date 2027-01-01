// SPDX-License-Identifier: GPL-2.0-only
/* Synthetic traffic. No wall clock, hardware interrupt or watchdog model. */
#include <assert.h>
#include <stdbool.h>
#include <limits.h>
#include <stdio.h>
#include <stdint.h>

typedef uint8_t u8;
typedef uint16_t u16;
enum mt76_txq_id { BE, MT_TXQ_PSD };
struct ieee80211_sta { void *addr; };
struct ieee80211_tx_info { int flags; };
struct ieee80211_hdr { int frame_control; };
struct sk_buff { void *data; struct ieee80211_tx_info info; };
struct sk_buff_head { int count, lock; };
struct mt76_txq { int wcid, send_bar, aggr, agg_ssn; };
struct ieee80211_txq {
    struct ieee80211_sta *sta;
    void *vif;
    int tid;
    struct mt76_txq drv_priv[1];
};
struct mt76_wcid {
    int flags, phy_idx, non_aql_packets, tx_info;
    struct sk_buff_head tx_offchannel;
};
struct mt76_queue { int queued, ndesc, lock; bool stopped, blocked; };
struct mt76_dev;
struct mt76_phy {
    struct mt76_dev *dev;
    struct mt76_queue *q_tx[2];
    int state;
    bool offchannel;
};
struct ops {
    int drv_flags;
    void (*kick)(struct mt76_dev *, struct mt76_queue *);
    void (*tx_cleanup)(struct mt76_dev *, struct mt76_queue *, bool);
};
struct mt76_dev {
    int chip, mmio;
    struct ops *drv, *queue_ops;
    struct mt76_phy phy, *phys[2];
};
static struct ieee80211_txq stations[2];
static struct mt76_wcid ids[2];
static struct sk_buff frame;
static int left[2], sent[2], quota, in_burst, next, rounds, pending, resched;
static int bh, rcu, depth, visits, setup_err, hw_err, fifo, undo_hw, undo_led;
#define mt76_chip(d) ((d)->chip)
#define mt76_is_mmio(d) ((d)->mmio)
#define MT_TXQ_FREE_THR 32
#define MT_MAX_NON_AQL_PKT 16
#define MT_WCID_FLAG_PS 0
#define MT76_RESET 0
#define MT76_STATE_REGISTERED 1
#define MT_DRV_HW_PS_BUFFERING 1
#define MT_DRV_HW_MGMT_TXQ 2
#define MT_WCID_TX_INFO_SET 1
#define IEEE80211_TX_CTL_HW_80211_ENCAP 1
#define test_bit(i,p) (*(p) & (1 << (i)))
#define set_bit(i,p) (*(p) |= 1 << (i))
#define atomic_read(p) (*(p))
#define EXPORT_SYMBOL_GPL(x)
#define ARRAY_SIZE(a) (sizeof(a)/sizeof((a)[0]))
#define unlikely(x) (x)
#define IS_ENABLED(x) 1
#define WARN_ON(x) ((void)(x))
#define local_bh_disable() assert(++bh == 1)
#define local_bh_enable() assert(!rcu && !depth && --bh == 0)
#define rcu_read_lock() assert(bh && ++rcu == 1)
#define rcu_read_unlock() assert(--rcu == 0)
#define spin_lock(l) assert(!depth && !(*(l))++ && ++depth)
#define spin_unlock(l) assert(depth && --(*(l)) == 0 && --depth == 0)
#define mt76_worker_schedule(w) do { assert(!depth); resched++; } while (0)
#define mtxq_to_txq(q) (&stations[(q)->wcid])
#define mt76_txq_get_qid(t) BE
#define ieee80211_txq_aql_pending(h,t) false
#define IEEE80211_SKB_CB(s) (&(s)->info)
#define ieee80211_get_tx_rates(v,st,skb,r,n) ((void)info)
#define __mt76_wcid_ptr(d,i) (&ids[i])
#define mt76_dev_phy(d,i) (&(d)->phy)
#define ieee80211_txq_schedule_start(h,q) do { next = 0; rounds++; } while (0)
#define ieee80211_txq_schedule_end(h,q) assert(!depth)
#define ieee80211_next_txq(h,q) (next == 2 ? NULL : &stations[next++])
#define ieee80211_return_txq(h,t,f) ((void)0)
#define ieee80211_send_bar(v,a,t,s) do { (void)(v); (void)(a); (void)(t); (void)(s); } while (0)
#define skb_peek(h) ((h)->count ? &frame : NULL)
#define skb_queue_empty(h) (!(h)->count)
#define skb_get_queue_mapping(s) BE
#define ieee80211_is_data_present(fc) ((void)hdr, true)
#define ieee80211_is_bufferable_mmpdu(s) false
#define ieee80211_is_deauth(fc) false
#define __skb_unlink(s,h) do { assert(depth); (h)->count--; } while (0)
#define wcid_to_sta(w) NULL
#define mt76_txq_schedule_all(p) ((void)(p), visits++)
#define ieee80211_register_hw(h) hw_err
#define ieee80211_unregister_hw(h) (undo_hw++)
#define mt76_led_cleanup(p) (undo_led++)
#define mt76_worker_setup(h,w,f,n) setup_err
#define sched_set_fifo_low(t) (fifo++)

static struct sk_buff *mt76_txq_dequeue(struct mt76_phy *p, struct mt76_txq *q)
{
    assert(bh && rcu && !depth);
    if (!left[q->wcid] || in_burst == quota)
        return NULL;
    left[q->wcid]--;
    in_burst++;
    return &frame;
}
static int __mt76_tx_queue_skb(struct mt76_phy *phy, int qid, struct sk_buff *skb,
                               struct mt76_wcid *w, struct ieee80211_sta *sta, bool *stop)
{
    assert(depth && phy->q_tx[qid]->lock);
    phy->q_tx[qid]->queued++;
    if (stop)
        sent[w - ids]++;
    else
        pending++;
    return 0;
}
static void kick(struct mt76_dev *d, struct mt76_queue *q)
{
    /* Model the other VPE completing the previous burst between kicks. */
    assert(q->lock && q->queued <= q->ndesc);
    in_burst = q->queued = 0;
}
#include "worker.h"

static void stream(struct mt76_dev *dev, int burst, bool bounded)
{
    int passes = 0, max = 0;
    quota = burst;
    rounds = sent[0] = sent[1] = 0;
    left[0] = left[1] = 2048;
    do {
        int start = sent[0] + sent[1];
        resched = 0;
        mt76_txq_schedule(&dev->phy, BE);
        int n = sent[0] + sent[1] - start;
        if (n > max) max = n;
        assert(!depth && !bh && !rcu && ++passes <= 65);
        assert(!bounded || n <= 64);
        assert(resched == (bounded && n == 64));
    } while (resched);
    assert(sent[0] == 2048 && sent[1] == 2048);
    assert(max == (bounded ? 64 : 4096));
    printf("old=%d chip=%x mmio=%d burst=%d max_per_BH=%d rounds=%d\n",
           OLD, dev->chip, dev->mmio, burst, max, rounds);
}

int main(void)
{
    struct ops ops = { .kick = kick };
    struct mt76_queue q = { .ndesc = 512 };
    struct mt76_dev d = { .chip = 0x7663, .mmio = 1, .drv = &ops, .queue_ops = &ops };
    struct sk_buff_head h = { .count = 199 };
    d.phys[0] = &d.phy;
    d.phy.dev = &d;
    d.phy.q_tx[0] = &q;
    stations[1].drv_priv->wcid = 1;
    stream(&d, 7, !OLD);
    stream(&d, 200, !OLD);
    mt76_tx_worker_run(&d);
    assert(visits == (OLD ? 2 : 1));
    q.stopped = true;
    assert(mt76_txq_schedule_pending_wcid(&d.phy, ids, &h) < 0);
    assert(!resched && h.count == 199);
    q.stopped = false;
    do {
        int start = pending;
        resched = 0;
        int ret = mt76_txq_schedule_pending_wcid(&d.phy, ids, &h);
        assert((ret < 0) == !!h.count && resched == !!h.count);
        assert(!depth && (OLD || pending - start <= 64));
    } while (resched);
    assert(pending == 199 && !h.count);
    setup_err = -12;
    int ret = register_tail(&d);
    if (!OLD)
        assert(ret == -12 && !fifo && undo_hw == 1 && undo_led == 1 && !d.phy.state);
    else
        assert(!ret && fifo == 1);
    setup_err = fifo = 0;
    assert(!register_tail(&d) && fifo == OLD);
    d.mmio = 0;
    stream(&d, 7, false);
    d.mmio = 1;
    d.chip = 0x7603;
    stream(&d, 7, false);
    fifo = 0;
    assert(!register_tail(&d) && fifo);
}
