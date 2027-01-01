/* Exercise extracted mt76 code with deterministic TX and MCU events. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint32_t u32;
typedef uint8_t u8;
#define BIT(n) (1U << (n))
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define ffs __builtin_ffs
#define container_of(p, t, f) ((t *)((char *)(p) - offsetof(t, f)))
#include "alloc.h"

struct list_head { struct list_head *next, *prev; };
#define LIST_HEAD(n) struct list_head n = { &n, &n }
#define INIT_LIST_HEAD(h) ((h)->next = (h)->prev = (h))
#define list_empty(h) ((h)->next == (h))
#define list_first_entry(h, t, f) container_of((h)->next, t, f)
static int locked, rcu, visits, requeues, irqs;
#define spin_lock_bh(p) assert(++locked == 1)
#define spin_unlock_bh(p) assert(--locked == 0)
#define rcu_read_lock() assert(++rcu == 1)
#define rcu_read_unlock() assert(--rcu == 0)

static void enqueue(struct list_head *h, struct list_head *item)
{
	assert(list_empty(item));
	item->prev = h->prev;
	item->next = h;
	h->prev->next = item;
	h->prev = item;
}

static void list_del_init(struct list_head *item)
{
	assert(locked && rcu);
	item->prev->next = item->next;
	item->next->prev = item->prev;
	INIT_LIST_HEAD(item);
}

#if !OLD
static void list_splice_init(struct list_head *src, struct list_head *dst)
{
	assert(locked && rcu && list_empty(dst));
	if (list_empty(src))
		return;
	dst->next = src->next;
	dst->prev = src->prev;
	dst->next->prev = dst->prev->next = dst;
	INIT_LIST_HEAD(src);
}
#endif

struct napi_struct { bool missed; int repolls; };
struct mt76_wcid { struct list_head poll_list; int sta, idx, phy_idx; };
struct mt76_dev {
	u32 wcid_mask[1];
	struct list_head sta_poll_list;
	struct mt76_wcid *visible;
	struct napi_struct tx_napi;
};
struct mt76_queue { int hw_idx; };
struct mt7603_sta { struct mt76_wcid wcid; u32 tx_airtime_ac[4]; };
struct mt7603_dev {
	struct mt76_dev mt76;
	int tx_dma_check;
	struct { struct mt76_queue *q_tx[4]; struct { u32 cc_tx; } *chan_state; } mphy;
};
struct mt7615_phy { int mt76; };
struct mt7615_dev { struct mt76_dev mt76; struct mt7615_phy phy; };
struct mt7615_vif { struct { int band_idx; } mt76; };
struct mt7615_sta { struct mt76_wcid wcid; struct mt7615_vif *vif; };
struct ieee80211_vif { int type; struct mt7615_vif drv_priv[1]; };
struct ieee80211_sta {
	bool tdls;
	union { struct mt7603_sta a; struct mt7615_sta b; } drv_priv[1];
};

#define napi_schedule(n) ((n)->missed = true)
static bool napi_complete_done(struct napi_struct *n, int count)
{
	if (!n->missed)
		return true;
	n->missed = false;
	n->repolls++;
	return false;
}

enum { IEEE80211_AC_BE, IEEE80211_AC_BK, IEEE80211_AC_VI, IEEE80211_AC_VO };
#define MT_TXQ_PSD 4
#define mt76_queue_tx_cleanup(...) ((void)0)
#define mt7603_irq_enable(...) (irqs++)
#define mt76_worker_schedule(...) ((void)0)
#define mt76_wcid_ptr(d, i) ((d)->mt76.visible)
#define mt7603_wtbl4_addr(i) 0U
#define mt7603_wtbl_update(...) ((void)0)
#define ieee80211_sta_register_airtime(s, t, ...) ((void)(s), (void)(t))
static u32 mt76_rr(struct mt7603_dev *dev, u32 addr)
{
	assert(rcu && !locked);
	if (addr == 0 && ++visits < requeues) {
		/* A TX status from another CPU requeues the same station. */
		spin_lock_bh(NULL);
		enqueue(&dev->mt76.sta_poll_list, &dev->mt76.visible->poll_list);
		spin_unlock_bh(NULL);
	}
	return 0;
}

static int fail, rollbacks, pm;
#define MT7615_WTBL_STA 5
#define NL80211_IFTYPE_STATION 1
#define mt7615_ext_phy(d) (&(d)->phy)
#define mt76_connac_pm_wake(p, m) ((void)(p), fail == 1 ? -ETIMEDOUT : 0)
static int mt7615_mcu_add_bss_info(struct mt7615_phy *phy,
				    struct ieee80211_vif *vif,
				    struct ieee80211_sta *sta, bool add)
{
	if (add)
		return fail == 2 ? -EINVAL : 0;
	rollbacks++;
	return 0;
}
#define mt7615_mac_wtbl_update(...) ((void)0)
#define mt7615_mcu_sta_add(...) (fail == 3 ? -EIO : 0)
#define mt76_connac_power_save_sched(...) (pm++)
#include "path.h"

static void test_poll(void)
{
	struct mt7603_dev dev = {0};
	struct ieee80211_sta sta = {0};
	struct mt76_wcid *w = &sta.drv_priv->a.wcid;
	struct napi_struct *n = &dev.mt76.tx_napi;
	struct list_head *h = &dev.mt76.sta_poll_list;
	struct mt76_queue queues[4] = {0};

	for (int i = 0; i < 4; i++)
		dev.mphy.q_tx[i] = &queues[i];
	w->sta = 1;
	dev.mt76.visible = w;
	INIT_LIST_HEAD(h);
	INIT_LIST_HEAD(&w->poll_list);
	enqueue(h, &w->poll_list);
	requeues = 64;
	for (int i = 0; i < 64 && !irqs; i++) {
		mt7603_poll_tx(n, 64);
		assert(visits == (OLD ? 64 : i + 1));
		assert(!rcu && !locked);
	}
	assert(irqs == 1 && visits == 64 && list_empty(h));
	assert(n->repolls == (OLD ? 0 : 63));
	printf("mt7603: 64 TX reports, %d poll(s)\n", n->repolls + 1);

	visits = irqs = requeues = 0;
	dev.mt76.visible = NULL;
	enqueue(h, &w->poll_list);
	mt7603_poll_tx(n, 0);
	assert(irqs == OLD && visits == OLD);
	mt7603_poll_tx(n, 64);
	assert(list_empty(h) && visits == OLD && irqs == 1 + OLD);
}

static void test_add(int stage, int error, int type)
{
	struct mt7615_dev dev = {0};
	struct ieee80211_vif vif = { .type = type };
	struct ieee80211_sta sta = {0};
	u32 *mask = dev.mt76.wcid_mask;

	*mask = BIT(1); /* Never release a different client's slot. */
	pm = rollbacks = 0;
	fail = stage;
	for (int i = 0; i < 3; i++) {
		assert(mt7615_mac_sta_add(&dev.mt76, &vif, &sta) == error);
		assert((*mask & BIT(1)) && (OLD || *mask == BIT(1)));
	}
	assert(pm == (!OLD && stage > 1 ? 3 : 0));
	assert(rollbacks == (!OLD && stage == 3 && type ? 3 : 0));
	fail = 0;
	assert(mt7615_mac_sta_add(&dev.mt76, &vif, &sta) == (OLD ? -ENOSPC : 0));
	assert(*mask == (OLD ? 15 : 3));
	assert(pm == (OLD ? 0 : stage > 1 ? 4 : 1));
}

int main(void)
{
	test_poll();
	test_add(1, -ETIMEDOUT, NL80211_IFTYPE_STATION);
	test_add(2, -EINVAL, NL80211_IFTYPE_STATION);
	test_add(3, -EIO, NL80211_IFTYPE_STATION);
	test_add(3, -EIO, 0);
	printf("mt7663: after errors, next add %s\n", OLD ? "ENOSPC" : "OK");
	return 0;
}
