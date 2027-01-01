#!/bin/sh
# Run the actual MT7603 PSE reset sequence and remap wrappers against fake MMIO.
set -eu
[ "$#" = 1 ] || { echo "Usage: $0 prepared-mt76-dir" >&2; exit 2; }
dir=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sed -n '/^#define __mt76_rr(/p; /^#define mt76_rmw(/p; /^#define mt76_set(/p;
        /^#define mt76_clear(/p; /^#define mt76_poll_msec(/p' "$dir/mt76.h" > "$work/reset.h"
sed -n '/^u32 mt7603_reg_map(/,/^}/p' "$dir/mt7603/core.c" >> "$work/reset.h"
sed -n '/^static u32 mt7603_rr(/,/^}/p; /^static u32 mt7603_rmw(/,/^}/p' \
    "$dir/mt7603/init.c" >> "$work/reset.h"
sed -n '/^bool ____mt76_poll_msec(/,/^}/p' "$dir/util.c" >> "$work/reset.h"
sed -n '/^void mt7603_pse_client_reset(/,/^}/p' "$dir/mt7603/mac.c" >> "$work/reset.h"

${CC:-cc} -std=gnu11 -Wall -Werror -O2 -I"$work" -I"$dir" -x c -o "$work/test" - <<'C'
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#define BIT(n) (UINT32_C(1) << (n))
#define GENMASK(h, l) ((UINT32_MAX << (l)) & (UINT32_MAX >> (31 - (h))))
#define likely(x) (x)
#define container_of(p, type, member) ((type *)((char *)(p) - offsetof(type, member)))
#include "mt7603/regs.h"

typedef uint32_t u32;
struct mt76_dev;
struct mt76_bus_ops {
    u32 (*rr)(struct mt76_dev *, u32);
    u32 (*rmw)(struct mt76_dev *, u32, u32, u32);
    void (*wr)(struct mt76_dev *, u32, u32);
};
struct mt76_dev {
    const struct mt76_bus_ops *bus;
};
struct mt7603_dev {
    unsigned int reg_map_lock;
    const struct mt76_bus_ops *bus_ops;
    struct mt76_dev mt76;
};

#define RESET_ADDR (MT_CLIENT_BASE_PHYS_ADDR + MT_CLIENT_RESET_TX)
#define RESET_REQUESTS (MT_CLIENT_RESET_TX_R_E_1 | MT_CLIENT_RESET_TX_R_E_2)
#define RESET_STATUS (MT_CLIENT_RESET_TX_R_E_1_S | MT_CLIENT_RESET_TX_R_E_2_S)

static const struct {
    u32 addr, mask, set;
    bool read;
} expected[] = {
    { RESET_ADDR, RESET_REQUESTS | RESET_STATUS, 0 },
    { MT_WPDMA_GLO_CFG, 0, MT_WPDMA_GLO_CFG_FORCE_TX_EOF },
    { RESET_ADDR, 0, MT_CLIENT_RESET_TX_R_E_1 },
    { RESET_ADDR, 0, 0, true },
    { RESET_ADDR, 0, 0, true },
    { RESET_ADDR, 0, MT_CLIENT_RESET_TX_R_E_2 },
    { MT_WPDMA_GLO_CFG, 0, MT_WPDMA_GLO_CFG_SW_RESET },
    { RESET_ADDR, 0, 0, true },
    { RESET_ADDR, 0, 0, true },
    { RESET_ADDR, RESET_REQUESTS, 0 },
};
static unsigned int events, remaps, locked_accesses, sleeps;
static u32 window_base;
static bool irqs_off, fresh_remap;

static void spin_lock_irqsave_(unsigned int *lock) {
    assert(!irqs_off && !*lock);
    irqs_off = true;
    *lock = 1;
}
#define spin_lock_irqsave(lock, flags) ((flags) = irqs_off, spin_lock_irqsave_(lock))
static void spin_unlock_irqrestore(unsigned int *lock, unsigned long flags) {
    assert(irqs_off && *lock && !flags);
    *lock = 0;
    irqs_off = flags;
    fresh_remap = false;
}

static void usleep_range(int min, int max) {
    assert(!irqs_off && min == 10000 && max == 20000);
    sleeps++;
}

static void fake_wr(struct mt76_dev *mdev, u32 addr, u32 value) {
    (void)mdev;
    assert(addr == MT_MCU_PCIE_REMAP_2);
    assert(value == (RESET_ADDR & MT_MCU_PCIE_REMAP_2_BASE));
    window_base = value;
    fresh_remap = irqs_off;
    remaps++;
}

static void check_access(struct mt76_dev *mdev, u32 addr, u32 mask, u32 set, bool read) {
    struct mt7603_dev *dev = container_of(mdev, struct mt7603_dev, mt76);

    if (addr == MT_PCIE_REMAP_BASE_2 + (RESET_ADDR & MT_MCU_PCIE_REMAP_2_OFFSET)) {
        addr = window_base + addr - MT_PCIE_REMAP_BASE_2;
        if (fresh_remap && irqs_off && dev->reg_map_lock)
            locked_accesses++;
        fresh_remap = false;
    } else {
        assert(!irqs_off && !dev->reg_map_lock);
    }
    assert(events < sizeof(expected) / sizeof(expected[0]));
    assert(expected[events].addr == addr && expected[events].mask == mask &&
           expected[events].set == set && expected[events].read == read);
    events++;
}

static u32 fake_rr(struct mt76_dev *mdev, u32 addr) {
    check_access(mdev, addr, 0, 0, true);
    /* Each status bit becomes ready only after a poll sleep. */
    if (events == 5 && sleeps == 1)
        return MT_CLIENT_RESET_TX_R_E_1_S;
    if (events == 9 && sleeps == 2)
        return MT_CLIENT_RESET_TX_R_E_2_S;
    return 0;
}

static u32 fake_rmw(struct mt76_dev *mdev, u32 addr, u32 mask, u32 set) {
    check_access(mdev, addr, mask, set, false);
    return 0;
}

#include "reset.h"

int main(void) {
    const struct mt76_bus_ops mmio = { .rr = fake_rr, .rmw = fake_rmw, .wr = fake_wr };
    const struct mt76_bus_ops remap = { .rr = mt7603_rr, .rmw = mt7603_rmw };
    struct mt7603_dev dev = { .bus_ops = &mmio, .mt76.bus = &remap };

    mt7603_pse_client_reset(&dev);
    assert(events == sizeof(expected) / sizeof(expected[0]) && sleeps == 2);
    assert(!irqs_off && !dev.reg_map_lock);
    if (remaps != 8 || locked_accesses != 8) {
        fprintf(stderr, "FAIL MT7603 PSE reset: remaps=%u/8 IRQ-safe accesses=%u/8\n",
                remaps, locked_accesses);
        return 1;
    }
    puts("MT7603 PSE reset sequence, IRQ-safe remaps and unlocked poll sleeps OK");
    return 0;
}
C
"$work/test"
