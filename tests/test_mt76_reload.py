#!/usr/bin/env python3
"""Exercise WCID publication, station removal and N9 channel reads on a host."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

PATCHES = Path(__file__).resolve().parents[1] / "overlay/package/kernel/mt76/patches"
SOURCES = ["mac80211.c", "mt7615/main.c", "mt7615/mac.c"]


def section(source, start, end):
    i = source.index(start)
    return source[i:source.index(end, i)]


def run_case(tree, work, baseline):
    core, main, mac = [(tree / f).read_text() for f in SOURCES]
    pub = section(core, "if (published != wcid) {", "} else {") + "}"
    poll = section(mac[mac.index("void mt7615_mac_sta_poll("):],
                   "list_splice_init(", "addr = mt7615_mac_wtbl_addr")
    channel = section(main[main.index("int mt7615_set_channel("):],
                      "phy->noise = 0;", "\nout:")
    src = HARNESS.replace("/* publish */", pub).replace("/* poll */", poll)
    src = src.replace("/* channel */", channel)
    prog = work / "check"
    subprocess.run(["cc", "-std=gnu11", "-O2", "-Wall", "-Werror",
                    "-x", "c", "-", "-o", prog], input=src, text=True, check=True)
    subprocess.run([prog, str(int(baseline))], timeout=3, check=True)


HARNESS = r"""
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
typedef uint8_t u8;
typedef uint32_t u32;
struct node { struct node *prev, *next; };
struct wcid { struct node poll_list; unsigned idx; };
struct mt7615_sta { struct wcid wcid; };
static struct node list;
static struct wcid *visible;
static bool locked, remove_on_check;
static int mmio, polls;
static void init(struct node *p) { p->prev = p->next = p; }
static void list_del_init(struct node *p) {
    p->next->prev = p->prev;
    p->prev->next = p->next;
    init(p);
}
static bool list_empty(struct node *p) {
    bool empty = p->next == p;
    /* Teardown after the old unlocked empty test. */
    if (remove_on_check && !empty && !locked) {
        list_del_init(p->next);
        remove_on_check = false;
    }
    return empty;
}
static void publish(struct wcid *w) {
    visible = w;
    /* Simulate a concurrent RX/TXS enqueue immediately after publication.
     * Its consumer splices the node and pauses just before dequeue. */
    list.prev = list.next = &w->poll_list;
    w->poll_list.prev = w->poll_list.next = &list;
}
#define WARN_ON_ONCE(x) assert(!(x))
#define ewma_signal_init(x) ((void)0)
#define mt76_wcid_init(w,b) init(&(w)->poll_list)
#define rcu_assign_pointer(slot,w) publish(w)
#define spin_lock_bh(l) do { assert(!locked); locked = true; } while (0)
#define spin_unlock_bh(l) do { assert(locked); locked = false; } while (0)
#define list_splice_init(src,dst) ((void)0)
#define mt76_wcid_ptr(dev,i) visible
#define rcu_read_lock() ((void)0)
#define sta_poll_list list
#define list_first_entry(p,t,field) ({ \
    if ((p)->next == (p)) return -1; \
    (t *)((char *)(p)->next - offsetof(t,field)); })
static int test_poll(int scenario) {
    static struct mt7615_sta station, replacement;
    struct mt7615_sta *msta;
    struct wcid *wcid = &station.wcid, *published = NULL;
    init(&list);
    init(&wcid->poll_list);
    /* publish */
    assert(visible == wcid);
    if (scenario != 0) publish(wcid);
    remove_on_check = scenario == 1;
    if (scenario == 2) visible = NULL;
    if (scenario == 4) visible = &replacement.wcid;
    locked = true;
    int visits = 0;
    /* poll */
        (void)clear;
        assert(!locked);
        if (msta != &station) return -1;
        if (++visits > 1) return -2;
    }
    assert(!locked);
    return visits;
}
static bool sample(int ch) { polls++; return mmio == ch; }
#define mt76_poll_msec(dev,reg,mask,ch,t) sample(ch)
#define mt76_rr(dev,reg) mmio
#define is_mt7663(x) n9
#define mt7615_firmware_offload(x) false
#define dev_warn_ratelimited(...) ((void)0)
#define WRITE_ONCE(x,v) ((x) = (v))
struct chan { u8 hw_value; };
struct mphy { struct {struct chan *chan;} chandef; };
struct phy { int noise; u8 chfreq; struct mphy *mt76; };
static int get_channel(bool n9, int hw) {
    struct chan chan = {36};
    struct mphy mphy = {{&chan}};
    struct phy st = {.mt76 = &mphy}, *phy = &st;
    mmio = hw;
    polls = 0;
    /* channel */
    assert(polls == (int)n9);
    return phy->chfreq;
}
int main(int argc, char **argv) {
    int old = atoi(argv[1]);
    int visits = test_poll(0);
    int removed = test_poll(1);
    int orphan = test_poll(2);
    int replaced = test_poll(4);
    int channel = get_channel(true, 44);
    printf("%s: self-linked=%d, removal=%d, unpublished=%d, replaced=%d, channel=%d\n",
           old ? "before" : "after", visits == -2, removed, orphan, replaced, channel);
    assert(visits == (old ? -2 : 1));
    assert(removed == (old ? -1 : 1));
    assert(orphan == old && replaced == old);
    assert(test_poll(3) == 1);
    assert(channel == (old ? 44 : 36));
    assert(get_channel(true, 0) == 36 && get_channel(true, 36) == 36);
    assert(get_channel(false, 44) == 44);
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mt76", type=Path, help="OpenWrt patched mt76 build directory")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        tree = work / "src"
        (tree / "mt7615").mkdir(parents=True)
        for f in SOURCES:
            shutil.copyfile(args.mt76 / f, tree / f)
        for reverse in (True, False):
            for number in ((908, 907) if reverse else (907, 908)):
                [patch] = PATCHES.glob(f"{number}-*.patch")
                subprocess.run(["patch", "--batch", "--fuzz=0", "-p1",
                                "-R" if reverse else "-N", "-i", str(patch)],
                               cwd=tree, check=True)
            run_case(tree, work, reverse)
        for f in SOURCES:
            if (tree / f).read_bytes() != (args.mt76 / f).read_bytes():
                raise AssertionError(f"Patch round trip changed {f}")


if __name__ == "__main__":
    main()
