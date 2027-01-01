#!/bin/sh
# Exercise the real EcoNet timer IRQ handler with a minimal host fixture.
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 linux-source-dir" >&2; exit 2; }
src="$1/drivers/clocksource/timer-econet-en751221.c"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed -n '/^static irqreturn_t cevt_interrupt(/,/^}/p' "$src" > "$work/handler.h"
test -s "$work/handler.h"
${CC:-cc} -std=c99 -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$work" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <stdint.h>

#define U32_MAX UINT32_MAX
#define IRQ_NONE 0
#define IRQ_HANDLED 1
typedef int irqreturn_t;
struct clock_event_device {
    unsigned *cpumask;
    void (*event_handler)(struct clock_event_device *);
};
static unsigned cpu = 1;
static struct clock_event_device econet_timer_pcpu = { .cpumask = &cpu };
static int pending, handled;
static uint32_t compare;
#define this_cpu_ptr(ptr) (ptr)
static unsigned cpumask_first(const unsigned *mask) { return *mask; }
static int cevt_is_pending(unsigned nr) { assert(nr == cpu); return pending; }
static uint32_t *reg_compare(unsigned nr) { assert(nr == cpu); return &compare; }
static void iowrite32(uint32_t value, uint32_t *addr) { *addr = value; }
static void count_event(struct clock_event_device *dev)
{
    assert(dev == &econet_timer_pcpu && compare == U32_MAX);
    handled++;
}
#include "handler.h"

int main(void)
{
    assert(cevt_interrupt(30, 0) == IRQ_NONE && !compare);
    pending = 1;
    assert(cevt_interrupt(30, 0) == IRQ_HANDLED && compare == U32_MAX);
    compare = 0;
    econet_timer_pcpu.event_handler = count_event;
    assert(cevt_interrupt(30, 0) == IRQ_HANDLED && handled == 1);
    return 0;
}
C
ulimit -c 0
"$work/test"
echo 'EcoNet HPT IRQ: spurious, missing handler and acknowledged callback OK'
