#!/bin/sh
# Exercise the driver before and after patches 15 and 23 on a temporary copy.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
base=$(realpath "$1")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$base/econet_qdma.c" "$tmp/"
cd "$tmp"
fix="$here/../overlay/package/kernel/econet-eth/patches/15-econet-eth-qdma-rx-refill.patch"
direct="$here/../overlay/package/kernel/econet-eth/patches/16-econet-eth-whnat-direct-tx.patch"
opt="$here/../overlay/package/kernel/econet-eth/patches/17-econet-eth-whnat-hotpath-opt.patch"
txbatch="$here/../overlay/package/kernel/econet-eth/patches/18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch"
cursor="$here/../overlay/package/kernel/econet-eth/patches/23-econet-eth-check-rx-dma-window.patch"
patch -R -s --batch --fuzz=0 -p1 < "$cursor"
# Isolate econet_qdma.c from multi-file patches and undo them before 15.
sed -n '/^--- a\/econet_qdma.c$/,/^--- a\/econet_whnat.c$/{ /^--- a\/econet_whnat.c$/!p; }' "$direct" > direct.patch
sed -n '/^--- a\/econet_qdma.c$/,/^--- a\/econet_whnat.c$/{ /^--- a\/econet_whnat.c$/!p; }' "$opt" > opt.patch
sed -n '/^--- a\/econet_qdma.c$/,/^--- a\/econet_whnat.c$/{ /^--- a\/econet_whnat.c$/!p; }' "$txbatch" > txbatch.patch
patch -R -s --batch --fuzz=0 -p1 < txbatch.patch
patch -R -s --batch --fuzz=0 -p1 < opt.patch
patch -R -s --batch --fuzz=0 -p1 < direct.patch
patch -R -s --batch --fuzz=0 -p1 < "$fix"
cat > check.c <<'EOF'
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
typedef uint16_t u16;
typedef uint32_t u32;
#define N 8
struct desc_info {u32 word;};
struct desc {struct desc_info info; u32 pkt_addr; struct {u32 raw[4];} msg;};
struct en75_q_rx_ent {void *buf; u32 dma_addr, dma_len;};
struct regs {u32 rx_cpui,rx_hwi;};
struct en75_q_rx {
    u32 cpu_i, next_rx, ndesc, headroom, buf_size;
    struct en75_q_rx_ent entry[N];
    struct desc desc[N];
    struct regs *qchain_regs;
};
struct en75_whnat_batch {int deliveries, duplicates;};
static struct en75_whnat_batch b;
#if FASTPATH
struct en75_whnat_poll_stats {u32 down, ret, drop;};
static struct en75_whnat_poll_stats wst;
#define process(q,n) en75_qdma_rx_process(q,n,&wst)
#else
#define process(q,n) en75_qdma_rx_process(q,n,&b)
#endif
enum dma_data_direction {RX};
struct page {char data[2048];};
static int grants;
static struct page *alloc_page(int *offset) {
    static struct page stub;
    *offset=0;
    if (!grants) return NULL;
    grants--;
    return &stub;
}
#define page_pool_dev_alloc_frag(pool,off,size) alloc_page(off)
#define page_pool_get_dma_dir(pool) RX
#define page_address(p) ((p)->data)
#define page_pool_get_dma_addr(p) 4096
#define WARN_ON_ONCE(x) assert(!(x))
#define dev_warn_ratelimited(...) ((void)0)
#define SKB_WITH_OVERHEAD(size) ((size)-320)
#define EN75_RX_ALIGN 2
#define WRITE_ONCE(x,v) ((x)=(v))
#define FIELD_PREP(field,x) (x)
#define ARRAY_SIZE(a) (sizeof(a)/sizeof((a)[0]))
#define likely(x) (x)
#define unlikely(x) (x)
#define dma_wmb() ((void)0)
static int cpui_writes;
#define en75_wreg(v,reg) (cpui_writes++, *(reg)=(v))
#define en75_rreg(reg) (*(reg))
/* The real handler hands off the buffer and clears dma_addr on consumption. */
static void en75_qdma_rx_process_one(struct en75_q_rx *q, u32 i,
                   enum dma_data_direction d
#if FASTPATH
                   , struct en75_whnat_poll_stats *unused
#else
                   , struct en75_whnat_batch *unused
#endif
                   ) {
    if (!q->entry[i].dma_addr) b.duplicates++;
    q->entry[i].dma_addr=0;
    b.deliveries++;
}
#include "tested.h"
int main(int argc, char **argv) {
    assert(argc==2);
    int fixed=atoi(argv[1]), cases=0, broken=0;
    for (int head=0;head<N;head++)
    for (int ready=1;ready<N;ready++)
    for (int limit=0;limit<=ready;limit++) {
        struct regs regs={.rx_hwi=(head+ready)%N};
        struct en75_q_rx q={.ndesc=N,.buf_size=2048,.headroom=64,
            .cpu_i=(head+N-1)%N,.next_rx=head,.qchain_regs=&regs};
        b=(struct en75_whnat_batch){};
        for(int i=0;i<N;i++) q.entry[i].dma_addr=4096;
        grants=limit;
        assert(process(&q,N)==ready);
        assert((q.cpu_i+1)%N==(head+limit)%N);
        /* The hardware has received nothing more. Retry twice under
         * pressure, then recover enough buffers to refill the ring. */
        for(int r=0;r<3;r++) {
            grants=r==2?N:0;
            int n=process(&q,N);
            assert(n==(fixed?0:ready-limit));
        }
        assert(b.duplicates==(fixed?0:3*(ready-limit)));
        assert(b.deliveries-b.duplicates==ready);
        assert((q.cpu_i+1)%N==regs.rx_hwi);
        for(int i=0;i<N;i++)assert(q.entry[i].dma_addr!=0);
        broken+=!!b.duplicates;
        cases++;
    }
    printf("%s: %d cases, %d with duplicate processing\n",fixed?"after":"before",cases,broken);
    if (!fixed) return 0;

    /* Consume across the wrap with two missing replacements. New frames
     * arrive before the next poll. A one-packet budget may only consume
     * the new data, even if refilling the earlier holes fails again. */
    struct regs regs={.rx_hwi=1};
    struct en75_q_rx q={.ndesc=N,.buf_size=2048,.headroom=64,
        .cpu_i=5,.next_rx=6,.qchain_regs=&regs};
    b=(struct en75_whnat_batch){};
    for (int i=0;i<N;i++) q.entry[i].dma_addr=4096;
    grants=1;
    assert(process(&q,3)==3);
    assert(q.next_rx==1 && regs.rx_cpui==6);
    regs.rx_hwi=3;
    assert(process(&q,1)==1);
    assert(q.next_rx==2 && regs.rx_cpui==6);
    grants=N;
    assert(process(&q,1)==1);
    assert(q.next_rx==3 && regs.rx_cpui==2);
    cpui_writes=0;
    assert(process(&q,N)==0);
    assert(cpui_writes==0); /* empty refill skips dma_wmb + uncached rx_cpui MMIO */
    assert(b.deliveries==5 && !b.duplicates);
    for (int i=0;i<N;i++) assert(q.entry[i].dma_addr!=0);
    /* Zero-grant OOM on a new arrival also avoids spurious rx_cpui write. */
    regs.rx_hwi=4; grants=0; cpui_writes=0;
    assert(process(&q,1)==1 && cpui_writes==0 && q.next_rx==4 && regs.rx_cpui==2);
    /* An impossible cursor must not cause even one buffer handoff. */
    regs.rx_hwi=UINT32_MAX;
    b=(struct en75_whnat_batch){};
    assert(process(&q,2*N)==(fixed==2?0:2*N));
    printf("invalid cursor, patch 23 %s: delivered=%d duplicates=%d\n",
           fixed==2?"on":"off", b.deliveries, b.duplicates);
    if (fixed==1) { assert(b.duplicates>0); return 0; }
    assert(!b.duplicates && !b.deliveries && !cpui_writes && q.next_rx==4);
    regs.rx_hwi=3; /* wraps into the still unposted slot */
    assert(!process(&q,N) && !b.deliveries && q.next_rx==4);
    regs.rx_hwi=5; grants=N;
    assert(process(&q,N)==1 && b.deliveries==1 && !b.duplicates);
#if FASTPATH == 2
    for (int next=0;next<N;next++)
        for (int last=0;last<N;last++)
            for (int hw=0;hw<=N;hw++)
                assert(en75_rx_cursor_valid(next,last,N,hw) ==
                       (hw<N && (hw+N-next)%N <= (last+N-next)%N));
#endif
    puts("Ring wrap with delayed refill, new arrivals, split budgets and empty-refill MMIO skip OK");
}
EOF
for fixed in 0 1 2; do
    if [ "$fixed" = 1 ]; then
        patch -s --batch --fuzz=0 -p1 < "$fix"
        patch -s --batch --fuzz=0 -p1 < direct.patch
        patch -s --batch --fuzz=0 -p1 < opt.patch
        patch -s --batch --fuzz=0 -p1 < txbatch.patch
    elif [ "$fixed" = 2 ]; then
        patch -s --batch --fuzz=0 -p1 < "$cursor"
        cmp econet_qdma.c "$base/econet_qdma.c"
    fi
    sed -n '/^static inline u32 en75_ring_next(/,/^}/p
            /^static inline u32 en75_ring_prev(/,/^}/p
            /^static inline bool en75_rx_cursor_valid(/,/^}/p
            /^static .* en75_fill_rx_queue(/,/^}/p
            /^static int en75_qdma_rx_process(/,/^}/p' econet_qdma.c > tested.h
    cc -DFASTPATH="$fixed" -std=gnu11 -O2 -Wall -Werror check.c -o check
    ./check "$fixed"
done
