// SPDX-License-Identifier: GPL-2.0-only
/* Exercise the driver's setters against individual RX and TX NAPI instances. */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define WRITE_ONCE(x, v) ((x) = (v))
#define mutex_lock(p) do { assert(!*(p)); *(p) = 1; } while (0)
#define mutex_unlock(p) do { assert(*(p)); *(p) = 0; } while (0)
#define lockdep_assert_held(p) assert(*(p))
/* Only decimal, representable strings are passed to these stubs. */
#define kstrtouint(s, base, out) ((*(out) = strtoul(s, NULL, base)), 0)
#define kstrtoul kstrtouint

struct kernel_param;
struct napi_struct { unsigned defer_hard_irqs; unsigned long gro_flush_timeout; };
struct queue { struct napi_struct napi; };
struct en75_qdma {
    int id;
    struct queue q_rx[2], q_tx_done[1];
};
static int en75_qdma_list_lock;
static struct en75_qdma *en75_qdmas[2];
static unsigned rx_defer_irqs;
static unsigned long rx_defer_ns;
#include "defer.h"

static void publish(struct en75_qdma *qdma)
{
    int id = qdma->id;
#include "publish.h"
}

static void unpublish(struct en75_qdma *qdma)
{
#include "unpublish.h"
}

static void check(struct en75_qdma *q, unsigned irqs, unsigned long ns)
{
    assert(!en75_qdma_list_lock);
    for (int i = 0; i < ARRAY_SIZE(q->q_rx); i++) {
        assert(q->q_rx[i].napi.defer_hard_irqs == irqs);
        assert(q->q_rx[i].napi.gro_flush_timeout == ns);
    }
    assert(!q->q_tx_done[0].napi.defer_hard_irqs);
    assert(!q->q_tx_done[0].napi.gro_flush_timeout);
}

int main(void)
{
    struct en75_qdma a = {.id = 0}, b = {.id = 1};
    publish(&a);
    check(&a, 0, 0);
    assert(!en75_set_rx_defer_irqs("2", NULL));
    assert(!en75_set_rx_defer_ns("50000", NULL));
    check(&a, 2, 50000);
    publish(&b);
    check(&b, 2, 50000);
    assert(!en75_set_rx_defer_ns("2000000", NULL));
    assert(!en75_set_rx_defer_irqs("64", NULL));
    assert(en75_set_rx_defer_ns("2000001", NULL) == -EINVAL);
    assert(en75_set_rx_defer_irqs("65", NULL) == -EINVAL);
    check(&a, 64, 2000000);
    check(&b, 64, 2000000);
    unpublish(&b);
    assert(!en75_set_rx_defer_irqs("0", NULL));
    assert(!en75_set_rx_defer_ns("0", NULL));
    check(&a, 0, 0);
    check(&b, 64, 2000000);
    publish(&b);
    check(&b, 0, 0);
    unpublish(&a);
    unpublish(&b);
    assert(!en75_qdmas[0] && !en75_qdmas[1]);
    puts("QDMA live RX defer, parameter bounds, TX isolation and re-registration OK");
}
