// SPDX-License-Identifier: GPL-2.0-only
/* Count RX work, without simulating DMA timing or TX completion costs. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef unsigned int u32, __le32;
enum rx_pkt_type { DATA, PKT_TYPE_TXRX_NOTIFY, PKT_TYPE_TXS };
struct sk_buff { u32 cb[1]; };
struct mt76_queue { int flags, tail, buf_size, buf_offset; struct sk_buff *rx_head; };
struct mt76_dev;
struct napi_struct { struct mt76_dev *dev; };
struct ops {
    void (*rx_poll_complete)(struct mt76_dev *, int);
    bool (*rx_check)(struct mt76_dev *, void *, int);
    void (*rx_skb)(struct mt76_dev *, int, struct sk_buff *, u32 *);
    void (*rx_rro_ind_process)(struct mt76_dev *, void *);
};
struct mt76_dev {
    struct mt76_queue q_rx[1];
    struct napi_struct napi[1];
    struct ops *drv;
    bool mt7663;
};
static int completions;
#define is_mt7663(d) ((d)->mt7663)
#define mt76_priv(d) (d)
#define rcu_read_lock() ((void)0)
#define rcu_read_unlock() ((void)0)
#define mt76_rx_poll_complete(dev, qid, napi) ((void)0)
#define napi_complete(napi) true
struct mt7615_dev { struct mt76_dev mt76; };
static int notify, status, packets, released, refills, control_count;
static enum rx_pkt_type control;
static struct sk_buff skb_buf;

/* The mock descriptor's first word is the decoded packet type. */
#define container_of(p, type, member) ((type *)(p))
#define le32_get_bits(word, mask) (word)
#define mt7615_mac_tx_free(d, data, len) ((void)(d), notify++)
#define mt7615_mac_add_txs(d, rxd) ((void)(d), status++)
#define IS_ENABLED(x) 0
#define MT_QFLAG_WED_RRO_EN 1
#define mt76_queue_is_wed_rx(q) false
#define mt76_queue_is_wed_tx_free(q) false
#define mt76_queue_is_wed_rro_ind(q) false
#define mt76_queue_is_wed_rro(q) false
#define mt76_queue_is_wed_rro_rxdmad_c(q) false
#define Q_READ(q, field) 0
#define PTR_ERR(p) ((intptr_t)(p))
#define SKB_WITH_OVERHEAD(size) (size)
#define dev_kfree_skb(skb) assert(0)
#define mt76_add_fragment(...) assert(0)
#define napi_build_skb(data, size) (&skb_buf)
#define skb_reserve(skb, off) assert(!(off))
#define skb_mark_for_recycle(skb) ((void)0)
#define __skb_put(skb, len) ((void)0)
#define mt76_put_page_pool_buf(data, direct) (assert(direct), released++)
#define mt76_dma_rx_fill(dev, q, poll) (refills++)

static unsigned char *mt76_dma_dequeue(struct mt76_dev *d, struct mt76_queue *q,
        bool flush, int *len, u32 *info, bool *more, bool *drop)
{
    static u32 words[16];
    if (q->tail == 511)
        return NULL;
    words[0] = q->tail++ < control_count ? control : DATA;
    *len = 8 * sizeof(u32);
    *info = 0;
    *more = *drop = false;
    return (unsigned char *)words;
}

static void receive(struct mt76_dev *d, int id, struct sk_buff *skb, u32 *info)
{
    packets++;
}

#include "rx.h"

static void complete(struct mt76_dev *d, int qid)
{
    assert(!qid && d->q_rx[0].tail == 511);
    completions++;
}

static void run(enum rx_pkt_type type, int count, int budget, bool bounded)
{
    struct ops ops = { .rx_check = mt7615_rx_check, .rx_skb = receive,
                       .rx_poll_complete = complete };
    struct mt7615_dev dev = { .mt76.drv = &ops, .mt76.mt7663 = bounded };
    struct mt76_queue *q = dev.mt76.q_rx;
    struct napi_struct *napi = dev.mt76.napi;
    napi->dev = &dev.mt76;
    q->buf_size = 2048;
    control = type;
    control_count = count;
    notify = status = packets = released = refills = completions = 0;
    int polls = 0;
    do {
        int start = q->tail;
        int done = mt76_dma_rx_poll(napi, budget);
        assert(done <= budget && (done == budget || completions == 1));
        if (bounded)
            assert(q->tail - start == done);
        assert(++polls <= 512);
    } while (!completions);
    assert(polls == (bounded ? 511 : 511 - count) / budget + 1);
    assert(packets == 511 - count && q->tail == 511 && completions == 1);
    assert(notify == (type == PKT_TYPE_TXRX_NOTIFY ? count : 0));
    assert(status == (type == PKT_TYPE_TXS ? count : 0));
    assert(released == count && refills >= polls);
    if (budget == 64 && bounded)
        printf("MT7663 RX: notify=%d txs=%d packets=%d polls=%d budget=%d\n",
               notify, status, packets, polls, budget);
}

int main(void)
{
    for (int budget = 1; budget <= 512; budget *= 2) {
        run(DATA, 0, budget, true);
        run(PKT_TYPE_TXRX_NOTIFY, 447, budget, true);
        run(PKT_TYPE_TXRX_NOTIFY, 511, budget, true);
        run(PKT_TYPE_TXS, 511, budget, true);
        run(PKT_TYPE_TXS, 511, budget, false);
    }
}
