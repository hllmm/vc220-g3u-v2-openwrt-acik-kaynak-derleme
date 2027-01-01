// SPDX-License-Identifier: GPL-2.0-only
/* Single-threaded QDMA harness. MMIO and DMA operations are simulated. */
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
typedef uint16_t u16;
typedef uint32_t u32;
typedef uintptr_t dma_addr_t;
#define N 64
#define QDMA_NUM_CHAINS 2
#define EN75_NUM_CHANNELS 8
#define EN75_NUM_QUEUES 8
#define ARRAY_SIZE(a) (sizeof(a)/sizeof((a)[0]))
#define container_of(p,t,f) ((t *)((char *)(p)-offsetof(t,f)))
#define unlikely(x) (x)
#define WARN_ON_ONCE(x) (assert(!(x)),0)
#define WRITE_ONCE(a,b) ((a)=(b))
#define IRQ_RING_IDX_MASK 0x1f0000
#define IRQ_DESC_IDX_MASK 0xffff
#define FIELD_GET(m,x) (((x)&(m))>>__builtin_ctz(m))
#define FIELD_PREP(m,x) (x)
#define atomic_inc(a) (++*(a))
#define atomic_dec(a) (--*(a))
#define atomic_sub(n,a) (*(a)-=(n))
#define atomic_read(a) (*(a))
#define get_etx_channel(m) 0
#define get_etx_queue(m) 0
#define netdev_get_tx_queue(d,i) (d)
#define skb_headlen(s) ((s)->len)
#define skb_tx_timestamp(s) ((void)0)
#define dma_map_single(d,p,n,dir) ((dma_addr_t)42)
#define dma_mapping_error(d,a) (map_error)
#define dma_unmap_single(d,a,n,dir) ((void)0)
#define dma_wmb() ((void)0)
#define en75_wreg(v,p) (*(p)=(v))
#define en75_rreg(p) (*(volatile __typeof__(*(p)) *)(p))
#define en75_tx_done_kick_arm(q) ((void)0)
#define get_qregs_doneq_state_head_index(s) 0
#define get_qregs_doneq_state_length(s) ((s)->len)
#define is_desc_info_done(i) ((i)->word != 0)
#define is_desc_info_dropped(i) false
#define dev_kfree_skb_any(s) assert(!((s)->freed++))
#define napi_consume_skb(s,b) do { assert(!held); (void)(b); assert(!((s)->freed++)); } while (0)
union en75_irq_purpose { int index; };
union irq_bit { int index; };
#define IRQ_PURPOSE(t,s,i) ((union en75_irq_purpose){(i)})
#define en751221_irq_bit(p) ((union irq_bit){(p).index})
#define en75_qdma_set_irqmask(q,b,x) ((void)(b))
static int scheduled;
#define napi_schedule(n) (++scheduled)
struct napi_struct { int complete; };
#define napi_complete(n) (++(n)->complete)
#define napi_complete_done(n,d) (assert(processed == (d)),napi_complete(n))
struct netdev_queue { int sent, bytes, packets, calls, stopped, wakes; };
struct sk_buff { struct netdev_queue *dev; int len, freed; };
union desc_msg { u32 raw[4]; };
struct desc_info { u32 word; };
struct desc { struct desc_info info; u32 next_idx, pkt_addr; union desc_msg msg; };
struct en75_q_tx_ent { struct sk_buff *skb; dma_addr_t dma_addr; u16 dma_len, freelist_next; };
struct chain { u32 tx_cpui, rx_hwi; };
struct en75_q_tx {
    int lock_bh, inflight, ndesc, freelist_head, freelist_tail;
    struct netdev_queue *stopped_txq;
    struct en75_q_tx_ent entry[N];
    struct desc desc[N];
    struct chain *qchain_regs;
    unsigned *debug_tx_cnt;
};
struct qregs_doneq_state { int len; };
struct regs { struct { unsigned pop_back; } done_queue; struct qregs_doneq_state state; };
struct en75_tx_doneq {
    struct napi_struct napi;
    struct en75_qdma *qdma;
    struct regs *regs;
    int size;
    u32 q[N];
};
struct en75_whnat_poll_stats { u32 down, ret, drop; };
struct en75_ppe { struct { int completed, completed_commits, down, poll_commits; } wifi; };
static void en75_whnat_stats_commit(struct en75_ppe *ppe,
                                    const struct en75_whnat_poll_stats *st)
{
    ppe->wifi.down += st->down;
    ppe->wifi.poll_commits++;
}
static void en75_whnat_add_completed(struct en75_ppe *ppe, u32 n)
{
    ppe->wifi.completed += n;
    ppe->wifi.completed_commits++;
}
struct eth { struct en75_ppe *ppe; };
struct en75_qdma {
    struct en75_q_tx q_tx[QDMA_NUM_CHAINS];
    struct en75_tx_doneq q_tx_done[1];
    struct regs *regs;
    struct eth *eth;
    struct en75_q_rx *q_rx;
};
struct en75_q_rx {
    struct napi_struct napi;
    struct en75_qdma *qdma;
    struct chain *qchain_regs;
    u32 cpu_i, next_rx, ndesc;
};
static int map_error, processed, available, polls, held, lock_acquires;
static void unlock(int **p) { assert(held && **p); held=**p=0; }
static int *lock(int *p) { assert(!held && !*p); held=*p=1; lock_acquires++; return p; }
static void spin_lock(int *p) { lock(p); }
static void spin_unlock(int *p) { assert(held && *p); held=*p=0; }
#define guard(type) int *scope_lock __attribute__((cleanup(unlock))) = lock
#define lockdep_assert_held(p) assert(*(p) && held)
#define netif_tx_stop_queue(q) do { assert(held); (q)->stopped=1; } while (0)
#define netif_tx_wake_queue(q) do { assert(held); (q)->stopped=0; (q)->wakes++; } while (0)
#define netdev_tx_sent_queue(q,n) do { assert(held); (q)->sent+=(n); } while (0)
static void netdev_tx_completed_queue(struct netdev_queue *q,int count,int bytes)
{
    assert(held && count && bytes);
    q->bytes+=bytes; q->packets+=count; q->calls++;
    assert(q->bytes<=q->sent);
}
static int en75_qdma_rx_process(struct en75_q_rx *q, int budget,
                                struct en75_whnat_poll_stats *wst)
{
    int n=available<budget ? available : budget;
    available-=n; processed+=n; polls++;
    wst->down += n;
    return n;
}
#include "path.h"
int main(void)
{
    struct netdev_queue txq={};
    struct regs regs={};
    struct chain chain={};
    struct en75_ppe ppe={};
    struct eth eth={&ppe};
    struct en75_qdma dma={.eth=&eth,.regs=&regs};
    struct en75_q_rx rx={.qdma=&dma,.ndesc=N,.qchain_regs=&chain};
    struct en75_q_tx *q=&dma.q_tx[0];
    struct en75_tx_doneq *done=&dma.q_tx_done[0];
    struct sk_buff frames[N]={};
    union desc_msg msg={};
    dma.q_rx=&rx;
    assert(EN75_RX_HEADROOM==64 && EN75_PTM_HEADROOM==32 && EN75_RX_ALIGN==2);
    assert(!en75_qdma_rx_napi_poll(&rx.napi,0) && !polls);
    available=128;
    assert(en75_qdma_rx_napi_poll(&rx.napi,128)==128 && processed==128 && !rx.napi.complete);
    assert(ppe.wifi.down==128 && ppe.wifi.poll_commits==1);
    processed=0; available=3;
    assert(en75_qdma_rx_napi_poll(&rx.napi,128)==3 && processed==3 && rx.napi.complete==1);
    assert(ppe.wifi.down==131 && ppe.wifi.poll_commits==2);
    processed=0; rx.next_rx=4; rx.cpu_i=2;
    chain.rx_hwi=UINT32_MAX;
    assert(!en75_qdma_rx_napi_poll(&rx.napi,128) && !scheduled);
    chain.rx_hwi=3; /* unposted gap */
    assert(!en75_qdma_rx_napi_poll(&rx.napi,128) && !scheduled);
    chain.rx_hwi=1; /* valid wrap after completion */
    assert(!en75_qdma_rx_napi_poll(&rx.napi,128) && scheduled==1);
    done->qdma=&dma; done->size=N; done->regs=&regs;
    q->ndesc=N; q->freelist_tail=N-1; q->qchain_regs=&chain;
    for (int i=0;i<N;i++) {
        q->entry[i].freelist_next=(i==N-1?0xffff:i+1);
        frames[i].len=60+i; frames[i].dev=&txq;
    }
    map_error=1;
    assert(en75_qdma_xmit(&dma,&frames[0],&msg,0)==-EIO);
    assert(!txq.sent && !txq.calls && !q->inflight && !q->freelist_head);
    map_error=0;
    /* Fill from WHNAT, then use the remaining 32 slots for regular TX. */
    for (int i=0;i<N-33;i++) {
        frames[i].dev=NULL;
        assert(!en75_qdma_xmit(&dma,&frames[i],&msg,0));
    }
    assert(en75_qdma_xmit(&dma,&frames[0],&msg,0)==-EBUSY);
    assert(!txq.sent && !txq.stopped);
    int bytes=0;
    for (int i=N-33;i<N-1;i++) {
        bytes+=frames[i].len;
        assert(en75_qdma_xmit(&dma,&frames[i],&msg,0)==(i==N-2?EBUSY:0));
    }
    assert(txq.stopped && txq.sent==bytes && !txq.calls);
    assert(en75_qdma_xmit(&dma,&frames[N-1],&msg,0)==-EBUSY && txq.sent==bytes);
    /* WHNAT frees the first slot without a BQL completion. */
    regs.state.len=1; done->q[0]=0;
    assert(!en75_poll_tx_complete(&done->napi,0) && !done->napi.complete);
    assert(!txq.stopped && txq.wakes==1 && !txq.calls && ppe.wifi.completed==1);
    for (int i=0;i<N-2;i++) done->q[i]=N-2-i;
    regs.state.len=N-2;
    lock_acquires=0;
    assert(en75_poll_tx_complete(&done->napi,N)==N-2);
    assert(lock_acquires==2); /* 62 completions batched into 2x 32-skb lock windows */
    assert(!q->inflight && txq.calls==1 && txq.packets==32 && txq.bytes==bytes);
    assert(ppe.wifi.completed==N-33 && ppe.wifi.completed_commits==2 && !held && done->napi.complete==1);
    for (int i=0;i<N-1;i++) assert(frames[i].freed==1);
    assert(!frames[N-1].freed);
}
