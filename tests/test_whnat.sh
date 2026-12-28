#!/bin/sh
# Compile the actual 09 packet path against small host-side skb/QDMA stubs.
# Requires a Linux C compiler with UAPI headers. No device or network access.
set -eu
cd "$(dirname "$0")/.."
patch=overlay/package/kernel/econet-eth/patches/09-econet-eth-whnat.patch
work=$(mktemp -d)
trap 'rm -f "$work/path.h" "$work/xmit.h" "$work/test"; rmdir "$work"' EXIT
# Preserve the evaluation count of the target Linux macro. A single-evaluation
# identity stub hides duplicate submission of an already consumed skb.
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
sed -n '/^+static bool en75_whnat_tuple(/,/^+\/\* All changes run under RTNL/ {
    /^+\/\* All changes run under RTNL/d
    s/^+//p
}' "$patch" > "$work/path.h"
${CC:-cc} -std=gnu11 -Wall -Werror -I"$work" -x c -o "$work/test" - <<'C'
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <linux/if_ether.h>
#include <linux/ip.h>
#include <linux/tcp.h>
#include <linux/udp.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
enum en75_whnat_dir { EN75_WIRED, EN75_WIFI_UP, EN75_WIFI_DOWN };
struct net_device { u8 dev_addr[6]; bool running; };
struct sk_buff {
    u8 *data, *mac;
    unsigned len, protocol, mark, ip_summed;
    bool redirected, gso, vlan;
    struct net_device *dev;
};
struct en75_foe_entry {
    unsigned ib1;
    struct { struct { unsigned sip, dip, sport, dport; } orig; } ipv4;
};
struct en75_whnat {
    struct net_device *vif;
    bool upstream;
    unsigned vid, handed, fallback, downstream, returned, dropped;
};
struct en75_ppe { struct en75_whnat wifi; };
struct nf_hook_state;
#define EN75_FOE_IB1_UDP (1U << 30)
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
#define READ_ONCE(x) (x)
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
#define rcu_dereference(d) (d)
#define rcu_dereference_bh(d) (d)
#define rcu_read_lock_bh() ((void)0)
#define rcu_read_unlock_bh() ((void)0)
#define atomic_inc(p) (++*(p))
#define skb_linearize(s) 0
#define skb_cow_head(s,n) 0
#define skb_push(s,n) ((s)->data -= (n), (s)->len += (n))
#define skb_pull(s,n) ((s)->data += (n), (s)->len -= (n))
#define netif_running(d) ((d)->running)
#include "xmit.h"
static int tx_rc, wifi_rc, tx, rx, drops, checks;
#define en75_whnat_xmit(q,s) tx_rc
#define dev_queue_xmit(s) (++tx,wifi_rc)
#define netif_receive_skb(s) (++rx)
#define dev_kfree_skb_any(s) (++drops)
#define eth_type_trans(s,d) (skb_pull(s,14),htons(ETH_P_IP))
#define en75_ppe_check_skb(p,s,i,w) (++checks)
#define en75_whnat_match_down(p,i,d) ((i) == 7)
static u16 get_unaligned_be16(const u8 *p) { return (p[0] << 8) | p[1]; }
static void put_unaligned_be16(u16 n, u8 *p) { p[0] = n >> 8; p[1] = n; }
static bool en75_whnat_lookup(struct en75_ppe *ppe, struct en75_foe_entry *k,
                              enum en75_whnat_dir dir)
{
    return k->ipv4.orig.sip == 0xc0000201 && k->ipv4.orig.dip == 0xc6336402 &&
           k->ipv4.orig.sport == 1234 && k->ipv4.orig.dport == 443 &&
           !k->ib1 && dir != EN75_WIRED;
}
#include "path.h"

int main(void)
{
    struct net_device ap = { .dev_addr = {2,1,2,3,4,5}, .running = true };
    struct en75_ppe ppe = { .wifi = { .upstream = true, .vid = 0xe01 } };
    _Alignas(4) u8 buf[96] = {}, original[96];
    struct sk_buff s = { .dev = &ap, .data = buf+40, .mac = buf+26,
                         .len = 40, .protocol = htons(ETH_P_IP) };
    struct iphdr *ip = (void *)s.data;
    ip->version = 4; ip->ihl = 5; ip->ttl = 64; ip->protocol = IPPROTO_TCP;
    ip->tot_len = htons(40); ip->saddr = htonl(0xc0000201); ip->daddr = htonl(0xc6336402);
    put_unaligned_be16(1234, s.data+20); put_unaligned_be16(443, s.data+22);
    s.data[32] = 0x50;
    memcpy(s.mac, ap.dev_addr, 6); s.mac[6] = 0x12;
    put_unaligned_be16(ETH_P_IP,s.mac+12);
    memcpy(original, buf, sizeof(buf));
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT); /* disabled */
    ppe.wifi.vif = &ap;
    assert(en75_whnat_candidate(&ppe,&s));
    s.gso = true; assert(!en75_whnat_candidate(&ppe,&s)); s.gso = false;
    s.vlan = true; assert(!en75_whnat_candidate(&ppe,&s)); s.vlan = false;
    ip->frag_off = htons(0x2000); assert(!en75_whnat_candidate(&ppe,&s)); ip->frag_off = 0;
    s.data[33] = 2; assert(!en75_whnat_candidate(&ppe,&s)); s.data[33] = 0;
    for (int i = 0; i < 2; i++) {
        tx_rc = i ? -EBUSY : -EIO;
        assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT);
        assert(s.dev == &ap && s.data == buf+40 && s.len == 40);
        assert(!memcmp(s.mac, original+26, 54));
    }
    tx_rc = 0;
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_STOLEN && !s.dev);
    assert(get_unaligned_be16(s.data+12) == 0x8100 && get_unaligned_be16(s.data+14) == 0xe01);
    assert(!en75_whnat_rx(&ppe,&s,7,15,1,0)); /* physical port */
    assert(en75_whnat_rx(&ppe,&s,7,15,0,0) && rx == 1 && checks == 1);
    assert(s.redirected && en75_whnat_ingress(&ppe,&s,NULL) == NF_ACCEPT);
    s.redirected = false; tx_rc = EBUSY; /* last descriptor accepted */
    assert(en75_whnat_ingress(&ppe,&s,NULL) == NF_STOLEN);
    assert(en75_whnat_rx(&ppe,&s,6,0x16,1,0) && drops == 1);
    ppe.wifi.vid++;
    assert(en75_whnat_rx(&ppe,&s,7,0x16,1,0) && drops == 2);
    ppe.wifi.vid--;
    put_unaligned_be16(0x5678, s.data+12);
    const int results[] = {NET_XMIT_CN, NET_XMIT_DROP, -ENETDOWN, NET_XMIT_SUCCESS};
    for (unsigned i=0;i<4;i++) {
        struct sk_buff frame = s;
        u8 saved[sizeof(buf)];
        memcpy(saved,buf,sizeof(buf));
        unsigned before_ok = ppe.wifi.downstream, before_bad = ppe.wifi.dropped;
        int before_tx = tx, before_free = drops;
        wifi_rc = results[i];
        assert(en75_whnat_rx(&ppe,&s,7,0x16,1,0) && s.dev == &ap);
        assert(tx == before_tx + 1 && drops == before_free);
        int bad = wifi_rc == NET_XMIT_DROP || wifi_rc < 0;
        assert(ppe.wifi.downstream == before_ok + !bad);
        assert(ppe.wifi.dropped == before_bad + bad);
        if (i != 3) { s=frame; memcpy(buf,saved,sizeof(buf)); }
    }
    assert(!memcmp(s.data, original+26, 54) && en75_whnat_download(&ppe,&s));
    /* Inline DSA + VLAN 35 + PPPoE IPv4. */
    s.data -= 16; s.len += 16;
    put_unaligned_be16(3, s.data+12); put_unaligned_be16(ETH_P_8021Q,s.data+16);
    put_unaligned_be16(35,s.data+18); put_unaligned_be16(ETH_P_PPP_SES,s.data+20);
    put_unaligned_be16(0x21,s.data+28);
    assert(en75_whnat_download(&ppe,&s));
    for (s.len = 0; s.len < 54; s.len++) assert(!en75_whnat_download(&ppe,&s));
    s.len = 70; s.data[53] ^= 1; assert(!en75_whnat_download(&ppe,&s));
    assert(ppe.wifi.handed == 2 && ppe.wifi.fallback == 2 && ppe.wifi.downstream == 2);
}
C
"$work/test"
echo "WHNAT host packet tests OK"
