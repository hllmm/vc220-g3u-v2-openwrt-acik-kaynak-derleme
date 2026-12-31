#!/bin/sh
# Compile the dual-band WHNAT packet and attachment paths against small host
# skb/QDMA stubs. Requires a Linux C compiler with UAPI headers.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -n "${KERNEL_DIR:-}" ]; then
    grep -E '^#define (NET_XMIT_(SUCCESS|DROP|CN)[[:space:]]|net_xmit_eval\()' \
        "$KERNEL_DIR/include/linux/netdevice.h" > "$work/xmit.h"
else
    cat > "$work/xmit.h" <<'EOF'
#define NET_XMIT_SUCCESS 0
#define NET_XMIT_DROP 1
#define NET_XMIT_CN 2
#define net_xmit_eval(e) ((e) == NET_XMIT_CN ? 0 : (e))
EOF
fi

python3 - "$work" <<'PY'
import pathlib, subprocess, sys

root = pathlib.Path('.')
work = pathlib.Path(sys.argv[1])
src = work / 'src'
src.mkdir()

def extract_whnat_patch(patch_path):
    lines = patch_path.read_text(encoding='utf-8').splitlines(keepends=True)
    res, keep, i = [], False, 0
    while i < len(lines):
        line = lines[i]
        if line.startswith('diff ') or (
            line.startswith('--- ') and (i == 0 or not lines[i - 1].startswith(('diff ', 'index ')))
        ):
            hdr, j = [line], i + 1
            while j < len(lines) and not lines[j].startswith('@@'):
                hdr.append(lines[j])
                j += 1
            plus = [l for l in hdr if l.startswith('+++ ')]
            fname = plus[0].split()[1].split('/', 1)[1] if plus else ''
            keep = (fname == 'econet_whnat.c')
            if keep:
                res.extend(hdr)
            i = j
            continue
        if keep:
            res.append(line)
        i += 1
    return ''.join(res)

for pname in (
    '09-econet-eth-whnat.patch',
    '13-econet-eth-rc6-dual-band-whnat.patch',
    '14-econet-eth-recheck-bridge-on-whnat-attach.patch',
    '16-econet-eth-whnat-direct-tx.patch',
    '17-econet-eth-whnat-hotpath-opt.patch',
    '18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch',
    '19-econet-eth-ipv6-whnat-actdp-and-stats.patch',
    '20-econet-eth-whnat-ipv6-guard.patch',
):
    sub = extract_whnat_patch(root / 'overlay/package/kernel/econet-eth/patches' / pname)
    if sub.strip():
        subprocess.run(['patch', '-p1', '--batch', '--fuzz=0'], cwd=src, input=sub, text=True, check=True)

text = (src / 'econet_whnat.c').read_text(encoding='utf-8')
guard = text[text.index('bool en75_whnat_ipv6;'):text.index('static const struct kernel_param_ops en75_whnat_ipv6_ops')]
assert text.count('en75_whnat_active_vifs++;') == 1
assert text.count('en75_whnat_active_vifs--;') == 1
assert 'synchronize_net();\n\ten75_whnat_active_vifs--;' in text
assert 'rcu_assign_pointer(wv->vif, dev);\n\ten75_whnat_active_vifs++;' in text
(work / 'guard.h').write_text(guard)
s = text.index('static bool en75_whnat_tuple(')
e = text.index('/* All changes run under RTNL')
v = text.index('static int en75_whnat_validate_dev(')
w = text.index('static int en75_whnat_enable_slot(', v)
(work / 'path.h').write_text(text[s:e] + text[v:w], encoding='utf-8')
PY

${CC:-cc} -std=gnu11 -Wall -Werror -I"$work" -x c -o "$work/test" - <<'C'
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <linux/if_ether.h>
#include <linux/ip.h>
#include <linux/ipv6.h>
#include <linux/tcp.h>
#include <linux/udp.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
enum en75_whnat_dir { EN75_WIRED, EN75_WIFI_UP, EN75_WIFI_DOWN };
#define EN75_WHNAT_MAX_VIFS 2
struct net_device {
    u8 dev_addr[6]; bool running; int refs; int tx_count;
    bool ieee80211_ptr, bridge, filter;
    int type, state;
    struct net_device *master;
};
#define ARPHRD_ETHER 1
#define BR_STATE_FORWARDING 3
#define netdev_master_upper_dev_get(d) ((d)->master)
#define netdev_need_ops_lock(d) false
#define netif_is_bridge_master(d) ((d)->bridge)
#define br_vlan_enabled(d) ((d)->filter)
#define br_port_get_stp_state(d) ((d)->state)
struct sk_buff {
    u8 *data, *mac;
    unsigned len, protocol, mark, ip_summed;
    bool redirected, gso, vlan;
    struct net_device *dev;
    struct sk_buff *next;
    unsigned seq;
};
struct en75_foe_entry {
    unsigned ib1;
    union {
        struct { struct { unsigned sip, dip, sport, dport; } orig; } ipv4;
        struct { u32 sip[4], dip[4]; u16 sport, dport; } ipv6;
    };
};
struct en75_whnat_vif {
    struct net_device *vif;
    u16 vid;
    u8 seq;
};
struct en75_whnat_poll_stats {
    u32 down;
    u32 down6;
    u32 ret;
    u32 drop;
};
struct en75_whnat {
    struct en75_whnat_vif vifs[EN75_WHNAT_MAX_VIFS];
    u32 down_flows, up_flows;
    bool upstream;
    unsigned handed, fallback, downstream, returned, dropped;
    unsigned batches, batched;
};
struct en75_ppe { struct en75_whnat wifi; struct net_device *ports[2]; };
struct nf_hook_state;
#define EN75_FOE_IB1_PKT_TYPE (7U << 25)
#define EN75_FOE_PKT_IPV6_5T_ROUTE 5U
#define EN75_FOE_IB1_UDP (1U << 30)
#define FIELD_PREP(m,x) (((u32)(x) << __builtin_ctz(m)) & (m))
struct kernel_param;
static int rtnl_busy, rtnl_held;
static int rtnl_trylock(void) {
    assert(!rtnl_held);
    if (rtnl_busy) return 0;
    return rtnl_held = 1;
}
static void rtnl_unlock(void) { assert(rtnl_held); rtnl_held = 0; }
static int kstrtobool(const char *val, bool *enabled) {
    if (strcmp(val, "1") && strcmp(val, "0")) return -EINVAL;
    *enabled = val[0] == '1';
    return 0;
}
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,v) ((x) = (v))
#include "guard.h"
static inline bool en75_whnat_ipv6_enabled(void) { return en75_whnat_ipv6; }
#define EN75_WHNAT_ETYPE 0x5678
#define EN75_WHNAT_VID_BASE 0xe00
#define EN75_PPE_CRSN_HIT_BIND_FORCE_CPU 0x16
#define EN75_PPE_CRSN_HIT_UNBIND 14
#define EN75_PPE_CRSN_HIT_UNBIND_RATE_REACH 15
#define VLAN_VID_MASK 4095
#define VLAN_HLEN 4
#define VLAN_ETH_HLEN 18
#define NF_ACCEPT 1
#define NF_STOLEN 2
#define CHECKSUM_NONE 0
#define CHECKSUM_PARTIAL 3
#define IS_ALIGNED(n,a) (!((n) % (a)))
#define skb_headlen(s) ((s)->len)
#define skb_is_redirected(s) ((s)->redirected)
#define skb_is_gso(s) ((s)->gso)
#define skb_vlan_tag_present(s) ((s)->vlan)
#define skb_shared(s) false
#define skb_mac_header_was_set(s) ((s)->mac != NULL)
#define skb_mac_header(s) ((s)->mac)
#define eth_hdr(s) ((struct ethhdr *)(s)->mac)
#define skb_reset_mac_header(s) ((s)->mac = (s)->data)
#define skb_set_network_header(s,n) ((void)0)
#define skb_set_redirected(s,v) ((s)->redirected = (v))
#define netdev_master_upper_dev_get_rcu(d) NULL
#define ether_addr_equal(a,b) (!memcmp(a,b,6))
#define ip_is_fragment(h) (ntohs((h)->frag_off) & 0x3fff)
#define ip_fast_csum(h,n) 0
#define rcu_dereference(d) (assert(rcu_depth == 1), (d))
static int rcu_depth;
#define rcu_read_lock() (++rcu_depth)
#define rcu_read_unlock() (assert(rcu_depth==1), --rcu_depth)
#define en75_whnat_inc_handed(w) (++(w)->handed)
#define en75_whnat_inc_fallback(w) (++(w)->fallback)
#define dev_hold(d) (++(d)->refs)
#define dev_put(d) (--(d)->refs)
#define likely(x) (x)
#define unlikely(x) (x)
#define skb_linearize(s) 0
#define skb_cow_head(s,n) 0
#define skb_push(s,n) ((s)->data -= (n), (s)->len += (n))
#define __skb_pull(s,n) ((s)->data += (n), (s)->len -= (n))
#define skb_pull(s,n) __skb_pull(s,n)
#define netif_running(d) ((d)->running)
#define get_unaligned(p) ({ u32 __v; _Static_assert(sizeof(*(p)) == sizeof(__v), "u32"); memcpy(&__v, (p), sizeof(__v)); __v; })
#define put_unaligned(v,p) do { u32 __v = (v); _Static_assert(sizeof(*(p)) == sizeof(__v), "u32"); memcpy((p), &__v, sizeof(__v)); } while (0)
#include "xmit.h"
static int tx_rc, wifi_rc, tx, rx, drops, checks;
#define en75_whnat_xmit(q,s) tx_rc
static int next_seq;
static bool detach_on_match;
static int dev_queue_xmit(struct sk_buff *s) {
    assert(!s->next && s->dev && s->dev->running && s->dev->refs == 0 && rcu_depth == 1);
    if (s->seq) assert(s->seq == ++next_seq);
    s->dev->tx_count++;
    tx++;
    return wifi_rc;
}
#define netif_receive_skb(s) (++rx)
#define dev_kfree_skb_any(s) (++drops)
#define eth_type_trans(s,d) (skb_pull(s,14),htons(ETH_P_IP))
#define en75_ppe_check_skb(p,s,i,w) (++checks)
/* Slot 7 belongs to VID 0xe02 (slot 0), slot 8 belongs to VID 0xe03 (slot 1). */
static bool en75_whnat_match_down(struct en75_ppe *p, u16 slot, const u8 *d, u16 vid) {
    (void)d;
    if (detach_on_match)
        p->wifi.vifs[0].vif = NULL;
    return (slot == 7 && vid == 0xe02) || (slot == 8 && vid == 0xe03);
}
static u16 get_unaligned_be16(const u8 *p) { return (p[0] << 8) | p[1]; }
static u32 get_unaligned_be32(const u8 *p) {
    return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | p[3];
}
static void put_unaligned_be16(u16 n, u8 *p) { p[0] = n >> 8; p[1] = n; }
static void put_unaligned_be32(u32 n, u8 *p) {
    p[0] = n >> 24; p[1] = n >> 16; p[2] = n >> 8; p[3] = n;
}
static bool en75_whnat_lookup(struct en75_ppe *ppe, struct en75_foe_entry *k,
                              enum en75_whnat_dir dir)
{
    (void)ppe;
    if ((k->ib1 & EN75_FOE_IB1_PKT_TYPE) ==
        FIELD_PREP(EN75_FOE_IB1_PKT_TYPE, EN75_FOE_PKT_IPV6_5T_ROUTE)) {
        return k->ipv6.sip[0] == 0x20010db8 && k->ipv6.dip[0] == 0x20010db8 &&
               k->ipv6.sip[3] == 1 && k->ipv6.dip[3] == 2 &&
               k->ipv6.sport == 443 && k->ipv6.dport == 54321 &&
               !(k->ib1 & EN75_FOE_IB1_UDP) && dir == EN75_WIFI_DOWN;
    }
    return k->ipv4.orig.sip == 0xc0000201 && k->ipv4.orig.dip == 0xc6336402 &&
           k->ipv4.orig.sport == 1234 && k->ipv4.orig.dport == 443 &&
           !k->ib1 && dir != EN75_WIRED;
}
#include "path.h"

static void test_reload_attach(void)
{
    struct net_device br = { .bridge = true };
    struct net_device lan = { .running = true };
    struct net_device ap = { .running = true, .ieee80211_ptr = true,
        .type = ARPHRD_ETHER, .state = BR_STATE_FORWARDING, .master = &br };
    struct en75_ppe ppe = { .ports = { &lan } };
    assert(en75_whnat_validate_dev(&ppe, &ap) == 0);
    /* Detachment after userspace checked brport/state, before the sysfs write. */
    ap.master = NULL;
    assert(en75_whnat_validate_dev(&ppe, &ap) == -EOPNOTSUPP);
    ap.master = &br;
    ap.state = 0;
    assert(en75_whnat_validate_dev(&ppe, &ap) == -EOPNOTSUPP);
    ap.state = BR_STATE_FORWARDING;
    br.filter = true;
    assert(en75_whnat_validate_dev(&ppe, &ap) == -EOPNOTSUPP);
    br.filter = false;
    assert(en75_whnat_validate_dev(&ppe, &ap) == 0);
}

int main(void)
{
    test_reload_attach();
    struct net_device ap5 = { .dev_addr = {2,1,2,3,4,5}, .running = true };
    struct net_device ap2 = { .dev_addr = {2,1,2,3,4,6}, .running = true };
    struct en75_ppe ppe = { .wifi = {
        .upstream = true,
        .vifs = { { .vif = NULL, .vid = 0xe02 }, { .vif = NULL, .vid = 0xe03 } },
    } };
    _Alignas(4) u8 buf[96] = {}, original[96];
    struct sk_buff s = { .dev = &ap5, .data = buf+40, .mac = buf+26,
                         .len = 40, .protocol = htons(ETH_P_IP) };
    struct iphdr *ip = (void *)s.data;
    ip->version = 4; ip->ihl = 5; ip->ttl = 64; ip->protocol = IPPROTO_TCP;
    ip->tot_len = htons(40); ip->saddr = htonl(0xc0000201); ip->daddr = htonl(0xc6336402);
    put_unaligned_be16(1234, s.data+20); put_unaligned_be16(443, s.data+22);
    s.data[32] = 0x50;
    memcpy(s.mac, ap5.dev_addr, 6); s.mac[6] = 0x12;
    put_unaligned_be16(ETH_P_IP,s.mac+12);
    memcpy(original, buf, sizeof(buf));

    struct en75_whnat_poll_stats st = {};
    /* Ingress runs under RCU in the kernel netfilter hook. */
    rcu_read_lock();
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT); /* disabled & up_flows==0 */
    ppe.wifi.vifs[0].vif = &ap5;
    ppe.wifi.vifs[1].vif = &ap2;
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT); /* fast-skip when up_flows==0 */
    ppe.wifi.up_flows = 1;
    assert(en75_whnat_candidate(&ppe,&s));
    for (int i = 0; i < 2; i++) {
        tx_rc = i ? -EBUSY : -EIO;
        assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT);
        assert(s.dev == &ap5 && s.data == buf+40 && s.len == 40);
        assert(!memcmp(s.mac, original+26, 54));
    }
    assert(ppe.wifi.fallback == 2 && ppe.wifi.handed == 0);
    tx_rc = 0;
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_STOLEN && !s.dev);
    assert(ppe.wifi.handed == 1);
    rcu_read_unlock();
    assert(get_unaligned_be16(s.data+12) == 0x8100 && get_unaligned_be16(s.data+14) == 0xe02);
    assert(!en75_whnat_rx(&ppe,&s,7,15,1,0,&st)); /* physical port */
    assert(en75_whnat_rx(&ppe,&s,7,15,0,0,&st) && rx == 1 && checks == 1 && st.ret == 1);
    assert(!ap5.refs);

    /* Cross-VID mismatch: valid 58-byte WHNAT frame for slot 7 (0xe02) tagged 0xe03 must drop in match_down */
    memcpy(buf, original, sizeof(buf));
    s = (struct sk_buff){ .data = buf + 22, .mac = buf + 22, .len = 58 };
    memcpy(s.data, original + 26, 12); /* dst + src MAC */
    put_unaligned_be16(0x5678, s.data + 12);
    put_unaligned_be16(0xe03, s.data + 14);
    put_unaligned_be16(ETH_P_IP, s.data + 16);
    assert(en75_whnat_rx(&ppe, &s, 7, 0x16, 1, 0, &st) && drops == 1 && st.drop == 1);

    /* Each band must transmit before en75_whnat_rx returns. 5 GHz (0xe02) + 2.4 GHz (0xe03) */
    _Alignas(4) u8 tmpl5[sizeof(buf)], tmpl2[sizeof(buf)];
    memcpy(tmpl5, buf, sizeof(buf));
    put_unaligned_be16(0xe02, tmpl5 + 22 + 14);
    memcpy(tmpl2, tmpl5, sizeof(buf));
    put_unaligned_be16(0xe03, tmpl2 + 22 + 14);

    struct sk_buff f5[4], f2[3];
    _Alignas(4) u8 d5[4][sizeof(buf)], d2[3][sizeof(buf)];
    ap5.tx_count = ap2.tx_count = 0;
    wifi_rc = NET_XMIT_SUCCESS;
    for (int i = 0; i < 4; i++) {
        memcpy(d5[i], tmpl5, sizeof(buf));
        f5[i] = (struct sk_buff){ .data = d5[i] + 22, .mac = d5[i] + 22, .len = 58 };
        assert(en75_whnat_rx(&ppe, &f5[i], 7, 0x16, 1, 0, &st));
        assert(ap5.tx_count == i+1 && !rcu_depth);
        assert(!memcmp(f5[i].data, original + 26, 12) && get_unaligned_be16(f5[i].data + 12) == ETH_P_IP);
    }
    for (int i = 0; i < 3; i++) {
        memcpy(d2[i], tmpl2, sizeof(buf));
        f2[i] = (struct sk_buff){ .data = d2[i] + 22, .mac = d2[i] + 22, .len = 58 };
        assert(en75_whnat_rx(&ppe, &f2[i], 8, 0x16, 1, 0, &st));
        assert(ap2.tx_count == i+1 && !rcu_depth);
        assert(!memcmp(f2[i].data, original + 26, 12) && get_unaligned_be16(f2[i].data + 12) == ETH_P_IP);
    }
    assert(ap5.tx_count == 4 && ap2.tx_count == 3);
    assert(st.down == 7 && !ppe.wifi.batches && !ppe.wifi.batched);

    /* Removing one AP between packets must not affect its peer. */
    ppe.wifi.vifs[1].vif = NULL;
    ap5.tx_count = ap2.tx_count = 0;
    int drops_before = drops;
    for (int i = 0; i < 2; i++) {
        memcpy(d5[i], tmpl5, sizeof(buf));
        f5[i] = (struct sk_buff){ .data = d5[i] + 22, .mac = d5[i] + 22, .len = 58 };
        assert(en75_whnat_rx(&ppe, &f5[i], 7, 0x16, 1, 0, &st));
        memcpy(d2[i], tmpl2, sizeof(buf));
        f2[i] = (struct sk_buff){ .data = d2[i] + 22, .mac = d2[i] + 22, .len = 58 };
        assert(en75_whnat_rx(&ppe, &f2[i], 8, 0x16, 1, 0, &st));
    }
    assert(ap5.tx_count == 2 && ap2.tx_count == 0 && drops == drops_before + 2);
    assert(ap5.refs == 0 && ap2.refs == 0 && !rcu_depth);
    /* A failed transmit consumes the frame too. Never submit/free it twice. */
    int submitted = tx;
    unsigned int down = st.down, failed = st.drop;
    for (int i = 0; i < 2; i++) {
        wifi_rc = i ? NET_XMIT_DROP : NET_XMIT_CN;
        memcpy(d5[i], tmpl5, sizeof(buf));
        f5[i] = (struct sk_buff){ .data = d5[i] + 22, .len = 58, .seq = i + 1 };
        assert(en75_whnat_rx(&ppe, &f5[i], 7, 0x16, 1, 0, &st));
        assert(tx == submitted + i + 1 && !rcu_depth);
    }
    assert(st.down == down+1 && st.drop == failed+1);
    assert(drops == drops_before + 2);
    /* The slot disappears after initial lookup but before the TX handoff. */
    detach_on_match = true;
    memcpy(d5[0], tmpl5, sizeof(buf));
    f5[0] = (struct sk_buff){ .data = d5[0] + 22, .len = 58 };
    assert(en75_whnat_rx(&ppe, &f5[0], 7, 0x16, 1, 0, &st));
    assert(drops == drops_before + 3 && tx == submitted + 2);
    assert(st.drop == failed + 2 && !rcu_depth);

    /* Opt-in IPv6 WHNAT download path (whnat_ipv6=0 rejects, whnat_ipv6=1 delivers). */
    detach_on_match = false;
    ppe.wifi.vifs[0].vif = &ap5;
    _Alignas(4) u8 v6dl[96] = {};
    /* Native Ethernet + IPv6 + TCP ports (en75_whnat_download) */
    put_unaligned_be16(ETH_P_IPV6, v6dl + 12);
    struct ipv6hdr *v6h = (void *)(v6dl + 14);
    v6h->version = 6; v6h->nexthdr = IPPROTO_TCP;
    v6h->saddr.s6_addr32[0] = htonl(0x20010db8); v6h->saddr.s6_addr32[3] = htonl(1);
    v6h->daddr.s6_addr32[0] = htonl(0x20010db8); v6h->daddr.s6_addr32[3] = htonl(2);
    put_unaligned_be16(443, v6dl + 14 + 40);
    put_unaligned_be16(54321, v6dl + 14 + 42);
    struct sk_buff sv6 = { .data = v6dl, .len = 14 + 40 + 4 };
    assert(!en75_whnat_ipv6);
    assert(en75_set_whnat_ipv6("bad", NULL) == -EINVAL);
    rtnl_busy = 1;
    assert(en75_set_whnat_ipv6("1", NULL) == -EBUSY && !en75_whnat_ipv6);
    rtnl_busy = 0;
    assert(!en75_whnat_download(&ppe, &sv6));
    assert(!en75_set_whnat_ipv6("1", NULL));
    assert(en75_whnat_download(&ppe, &sv6));
    /* PPPoE (0x0057) over VLAN 35 IPv6 download detection */
    _Alignas(4) u8 pppv6[112] = {};
    put_unaligned_be16(ETH_P_8021Q, pppv6 + 12);
    put_unaligned_be16(35, pppv6 + 14);
    put_unaligned_be16(ETH_P_PPP_SES, pppv6 + 16);
    put_unaligned_be16(0x0057, pppv6 + 24);
    memcpy(pppv6 + 26, v6dl + 14, 44);
    struct sk_buff sppp = { .data = pppv6, .len = 26 + 44 };
    assert(en75_whnat_download(&ppe, &sppp));
    /* Bound IPv6 WHNAT RX delivery vs disabled vs truncated */
    _Alignas(4) u8 rxv6[96] = {};
    memcpy(rxv6, original + 26, 12);
    put_unaligned_be16(0x5678, rxv6 + 12);
    put_unaligned_be16(0xe02, rxv6 + 14);
    put_unaligned_be16(ETH_P_IPV6, rxv6 + 16);
    memcpy(rxv6 + 18, v6dl + 14, 44);
    wifi_rc = NET_XMIT_SUCCESS;
    int tx_v6 = tx, drops_v6 = drops;
    assert(!en75_set_whnat_ipv6("0", NULL));
    sv6 = (struct sk_buff){ .data = rxv6, .len = 18 + 44 };
    assert(en75_whnat_rx(&ppe, &sv6, 7, 0x16, 1, 0, &st));
    assert(drops == drops_v6 + 1 && tx == tx_v6);
    en75_whnat_active_vifs = 1;
    assert(en75_set_whnat_ipv6("1", NULL) == -EBUSY && !en75_whnat_ipv6);
    en75_whnat_active_vifs = 0;
    assert(!en75_set_whnat_ipv6("1", NULL));
    en75_whnat_active_vifs = 2;
    assert(!en75_set_whnat_ipv6("1", NULL));
    assert(en75_set_whnat_ipv6("0", NULL) == -EBUSY && en75_whnat_ipv6);
    en75_whnat_active_vifs--;
    assert(en75_set_whnat_ipv6("0", NULL) == -EBUSY && !rtnl_held);
    /* Truncated IPv6 (< 18 + 40) must drop */
    sv6 = (struct sk_buff){ .data = rxv6, .len = 18 + 39 };
    assert(en75_whnat_rx(&ppe, &sv6, 7, 0x16, 1, 0, &st));
    assert(drops == drops_v6 + 2 && tx == tx_v6);
    /* Valid IPv6 delivers directly with protocol == htons(ETH_P_IPV6) */
    assert(st.down6 == 0);
    sv6 = (struct sk_buff){ .data = rxv6, .len = 18 + 44 };
    assert(en75_whnat_rx(&ppe, &sv6, 7, 0x16, 1, 0, &st));
    assert(tx == tx_v6 + 1 && sv6.protocol == htons(ETH_P_IPV6) && st.down6 == 1 && !rcu_depth);
    en75_whnat_active_vifs--;
    assert(!en75_set_whnat_ipv6("0", NULL) && !en75_whnat_ipv6 && !rtnl_held);
    return 0;
}
C
"$work/test"
echo "WHNAT dual-band fast-path immediate TX, inline VLAN strip, teardown and single-consumption tests OK"
