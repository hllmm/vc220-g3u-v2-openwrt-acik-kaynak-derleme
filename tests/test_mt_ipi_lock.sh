#!/bin/sh
# Run the real MIPS MT IPI callbacks on two host threads. DVPE follows MD00378:
# it returns the old EVP bit, clears it, and other VPEs stop only after a delay.
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 linux-source-dir" >&2; exit 2; }
src="$1/drivers/irqchip/irq-mips-cpu.c"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
{
    sed -n '/^static DEFINE_RAW_SPINLOCK(/p' "$src"
    for name in 'unsigned int mips_mt_cpu_irq_startup' 'void mips_mt_cpu_irq_ack' \
                'void mips_mt_send_ipi'; do
        sed -n "/^static $name(/,/^}/p" "$src"
    done
} > "$work/ipi.h"
[ "$(grep -c '^static .*mips_mt_' "$work/ipi.h")" -ge 3 ]
${CC:-cc} -std=gnu11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -pthread \
    -I"$work" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdio.h>

#define ROUNDS 20000
#define C_SW0 0x100u
#define WARN_ON(x) assert(!(x))
typedef unsigned long irq_hw_number_t;
typedef pthread_mutex_t raw_spinlock_t;
struct irq_data { irq_hw_number_t hwirq; };
static int cpu_data[2] = { 0, 1 };
static atomic_uint cause[2], evp = 1, overlaps;
static _Thread_local unsigned cpu, target, irqs_off;

#define DEFINE_RAW_SPINLOCK(x) raw_spinlock_t x = PTHREAD_MUTEX_INITIALIZER
#define smp_processor_id() cpu
#define cpus_are_siblings(a, b) ((a) < 2 && (b) < 2)
#define cpu_vpe_id(data) (*(data))
#define irqd_to_hwirq(d) ((d)->hwirq)
#define settc(tc) (target = (tc))
#define ehb() atomic_thread_fence(memory_order_seq_cst)
#define local_irq_save(f) do { (f) = irqs_off; irqs_off = 1; } while (0)
#define local_irq_restore(f) (irqs_off = (f))
#define clear_c0_cause(v) atomic_fetch_and(&cause[cpu], ~(v))
#define read_vpe_c0_cause() atomic_load(&cause[target])
#define write_vpe_c0_cause(v) atomic_store(&cause[target], (v))
static __attribute__((unused)) void raw_spin_lock(raw_spinlock_t *lock)
{
    assert(irqs_off);   /* An IPI may not re-enter on the owner. */
    pthread_mutex_lock(lock);
}
static __attribute__((unused)) void raw_spin_unlock(raw_spinlock_t *lock)
{
    assert(evp == 1);   /* The peer must run again before it can own the lock. */
    pthread_mutex_unlock(lock);
}
static void mask_mips_irq(struct irq_data *d) { assert(irqs_off); }
static void unmask_mips_irq(struct irq_data *d) { assert(irqs_off); }
static unsigned dvpe(void)
{
    unsigned old = atomic_exchange(&evp, 0);

    assert(irqs_off);
    if (!old)
        overlaps++;     /* Both VPEs issued DVPE. One may now stay stopped. */
    sched_yield();      /* The effect of DVPE is not instantaneous. */
    return old;
}
static void evpe(unsigned old)
{
    if (old & 1)
        evp = 1;
}
#include "ipi.h"

static void *vpe(void *arg)
{
    struct irq_data call = { 0 }, resched = { 1 };

    cpu = *(int *)arg;
    irqs_off = 1;       /* Hard IRQ or desc->lock held. */
    mips_mt_cpu_irq_startup(&call);
    for (int i = 0; i < ROUNDS; i++) {
        irqs_off = 0;
        mips_mt_send_ipi(i & 1 ? &call : &resched, !cpu);
        assert(!irqs_off);
        irqs_off = 1;
        mips_mt_cpu_irq_ack(&call);
        mips_mt_cpu_irq_ack(&resched);
    }
    return NULL;
}

int main(void)
{
    pthread_t threads[2];
    struct irq_data call = { 0 };

    for (int i = 0; i < 2; i++)
        assert(!pthread_create(&threads[i], NULL, vpe, &cpu_data[i]));
    for (int i = 0; i < 2; i++)
        assert(!pthread_join(threads[i], NULL));
    cause[0] = cause[1] = 0;
    cpu = 0;
    irqs_off = 0;
    mips_mt_send_ipi(&call, 1);
    assert(cause[1] == C_SW0 && !cause[0]);
    cpu = 1;
    irqs_off = 1;
    mips_mt_cpu_irq_ack(&call);
    assert(!cause[1]);
    printf("MIPS MT IPI: overlapping DVPE sections %u\n", atomic_load(&overlaps));
    return overlaps || evp != 1;
}
C
ulimit -c 0
timeout 60 "$work/test"
echo 'MIPS MT IPI: DVPE sections serialized, send and acknowledge OK'
