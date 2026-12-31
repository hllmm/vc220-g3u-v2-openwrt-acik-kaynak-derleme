#!/usr/bin/env python3
"""Run RC.4/RC.5 init, hotplug, tuning, and rpcd code with local fixtures."""
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile

if not __debug__:
    sys.exit('Run without -O')

repo = Path(__file__).resolve().parents[1]
source = repo / 'overlay/target/linux/econet/base-files'
tree_arg = sys.argv[1] if __name__ == '__main__' and len(sys.argv) > 1 else os.getenv('OWRT_DIR')
tree = Path(tree_arg).resolve() if tree_arg else None
base = (tree / 'target/linux/econet/base-files') if tree else source

if tree:
    for path in (
        'etc/config/vc220', 'etc/init.d/vc220-whnat', 'usr/libexec/vc220-whnat-watch',
        'etc/hotplug.d/net/98-vc220-whnat', 'etc/hotplug.d/net/99-vc220-tuning',
        'etc/rc.local', 'usr/share/rpcd/ucode/vc220.uc',
        'www/luci-static/resources/view/network/vc220.js',
        'usr/share/luci/menu.d/luci-app-vc220.json',
        'usr/share/rpcd/acl.d/luci-app-vc220.json',
        'etc/uci-defaults/99-vc220-ppe-fw4', 'etc/uci-defaults/99-vc220-defaults',
    ):
        assert (source / path).read_bytes() == (base / path).read_bytes(), path

init = (base / 'etc/init.d/vc220-whnat').read_text(encoding='utf-8')
watch = (base / 'usr/libexec/vc220-whnat-watch').read_text(encoding='utf-8')
hotplug = (base / 'etc/hotplug.d/net/98-vc220-whnat').read_text(encoding='utf-8')
tuning = (base / 'etc/hotplug.d/net/99-vc220-tuning').read_text(encoding='utf-8')
rclocal = (base / 'etc/rc.local').read_text(encoding='utf-8')
whnat_olc = (repo / 'deneysel/dual-vpe/whnat-olc.sh').read_text(encoding='utf-8')

for script in (init, watch, hotplug, tuning, rclocal, whnat_olc):
    sp.run(['sh', '-n'], text=True, input=script, check=True)


def localize(script):
    for path in ('/tmp/sysinfo', '/var/run', '/sys/class/net', '/etc/config'):
        script = script.replace(path, '.')
    return script


# 1. SQM / custom qdisc preservation & BQL allowlist in 99-vc220-tuning
with tempfile.TemporaryDirectory() as tmp:
    tdir = Path(tmp)
    (tdir / 'eth0/queues/tx-0/byte_queue_limits').mkdir(parents=True)
    (tdir / 'eth1/queues/tx-0/byte_queue_limits').mkdir(parents=True)
    (tdir / 'eth0/queues/tx-0/byte_queue_limits/limit_min').write_text('0\n')
    (tdir / 'eth1/queues/tx-0/byte_queue_limits/limit_min').write_text('32768\n')
    (tdir / 'tc_log').write_text('')
    tc_bin = tdir / 'fake_tc'
    tc_bin.write_text(
        '#!/bin/sh\n'
        'if [ "$1" = qdisc ] && [ "$2" = show ]; then\n'
        '  cat "./qdisc_$4" 2>/dev/null || true\n'
        '  exit 0\n'
        'fi\n'
        'echo "$*" >> ./tc_log\n'
    )
    tc_bin.chmod(0o755)
    local_tuning = localize(tuning).replace('/sbin/tc', str(tc_bin))
    tuning_script = tdir / 'tuning.sh'
    tuning_script.write_text(
        'uci() {\n'
        '  case "$3" in\n'
        '    vc220.bql.eth0_limit_min) echo "${BQL0:-32768}" ;;\n'
        '    vc220.bql.eth1_limit_min) echo "${BQL1:-0}" ;;\n'
        '  esac\n'
        '}\n' + local_tuning
    )

    # Case A: eth0 has pfifo_fast (upgrades to fq_codel), eth1 is managed by SQM (never touched)
    (tdir / 'sqm').write_text(
        "config queue 'eth1'\n\toption enabled '1'\n\toption interface 'eth1'\n"
    )
    (tdir / 'qdisc_eth0').write_text('qdisc pfifo_fast 0: root refcnt 2 bands 3\n')
    (tdir / 'qdisc_eth1').write_text('qdisc cake 8001: root refcnt 2\n')
    for dev in ('eth0', 'eth1'):
        sp.run(
            ['sh', str(tuning_script)],
            cwd=tdir,
            env={'PATH': '/usr/bin:/bin', 'ACTION': 'add', 'DEVICENAME': dev, 'BQL0': '16384', 'BQL1': '0'},
            check=True,
        )
    assert (tdir / 'eth0/queues/tx-0/byte_queue_limits/limit_min').read_text().strip() == '16384'
    assert (tdir / 'eth1/queues/tx-0/byte_queue_limits/limit_min').read_text().strip() == '0'
    assert (tdir / 'tc_log').read_text().splitlines() == ['qdisc replace dev eth0 root fq_codel']

    # Case B: custom qdisc (cake) WITHOUT sqm config + already fq_codel -> neither replaced
    (tdir / 'sqm').unlink()
    (tdir / 'tc_log').write_text('')
    (tdir / 'qdisc_eth0').write_text('qdisc fq_codel 0: root refcnt 2\n')
    (tdir / 'qdisc_eth1').write_text('qdisc cake 8002: root refcnt 2\n')
    for dev in ('eth0', 'eth1'):
        sp.run(
            ['sh', str(tuning_script)],
            cwd=tdir,
            env={'PATH': '/usr/bin:/bin', 'ACTION': 'add', 'DEVICENAME': dev, 'BQL0': '99999', 'BQL1': '8192'},
            check=True,
        )
    assert (tdir / 'eth0/queues/tx-0/byte_queue_limits/limit_min').read_text().strip() == '32768'
    assert (tdir / 'eth1/queues/tx-0/byte_queue_limits/limit_min').read_text().strip() == '8192'
    assert (tdir / 'tc_log').read_text().splitlines() == []

    # Case C: reload action updates BQL without running tc at all
    (tdir / 'qdisc_eth0').write_text('qdisc pfifo_fast 0: root refcnt 2\n')
    sp.run(
        ['sh', str(tuning_script)],
        cwd=tdir,
        env={'PATH': '/usr/bin:/bin', 'ACTION': 'reload', 'DEVICENAME': 'eth0', 'BQL0': '0'},
        check=True,
    )
    assert (tdir / 'eth0/queues/tx-0/byte_queue_limits/limit_min').read_text().strip() == '0'
    assert (tdir / 'tc_log').read_text().splitlines() == []

print('SQM/qdisc preservation and per-interface BQL allowlist OK')

# 2. WHNAT service, smart recovery, VLAN check, backoff, circuit breaker, and hotplug
shim = r'''
set -e
extra_command() { :; }
procd_add_reload_trigger() { [ "$*" = "vc220 firewall sqm wireless network" ]; }
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() { echo "$*" >> instances; }
config_load() { [ "$1" = sqm ]; }
config_foreach() { [ "$2" = queue ]; "$1" first; "$1" second; }
config_get_bool() { enabled=0; if [ "$2" = second ]; then enabled=$sqm; fi; }
iw() { echo "  type $mode"; }
uci() {
    case "$3" in
        vc220.whnat.enabled) echo "$on" ;;
        vc220.whnat.interface) echo "$iface" ;;
        *.flow_offloading) echo "$sw" ;;
        *.flow_offloading_hw) echo "$hw" ;;
        *) exit 72 ;;
    esac
}
'''
cases = r'''
check() {
    [ "$(cat "$state")" = "$1" ] && [ "$(cat "$control")" = "$2" ] ||
        { echo "Expected $1 $2, got $(cat "$state") $(cat "$control")"; exit 1; }
}
service_triggers
mkdir -p eth0/device phy1-ap0/brport phy1-ap0/master/bridge phy0-ap0/brport phy0-ap0/master/bridge
echo 0 > phy1-ap0/master/bridge/vlan_filtering
echo 0 > phy0-ap0/master/bridge/vlan_filtering
touch sqm
on=0 iface=phy1-ap0 mode=AP sw=1 hw=1 sqm=0
echo phy0-ap0 > "$control"
echo other > board_name
start_service
[ "$(cat "$control")" = phy0-ap0 ] && [ ! -f "$state" ] || exit 1
echo tplink,vc220-g3u-v2 > board_name
start_service
check disabled 0
on=1 iface='../../invalid'
start_service
check invalid 0
iface=phy1-ap0 sqm=1
start_service
check sqm 0
sqm=0 hw=0
start_service
check firewall 0
sw=0 hw=1
start_service
check firewall 0
[ ! -f instances ]
sw=1
rm "$control"
start_service
[ "$(cat "$state")" = driver ]
grep -qx 'command /usr/libexec/vc220-whnat-watch phy1-ap0' instances
echo 0 > "$control"
retry
check waiting 0
[ "$(cat "$last_error")" = brport_not_forwarding ]
echo 3 > phy1-ap0/brport/state
mode=managed
retry
check waiting 0
[ "$(cat "$last_error")" = not_ap_mode ]
mode=AP
retry
check active phy1-ap0
[ "$(cat "$reconnects")" = 0 ]

# Mid-run SQM check during retry disables WHNAT cleanly
sqm=1
retry
check sqm 0
[ "$(cat "$last_error")" = sqm_active ]
sqm=0
retry
check active phy1-ap0
[ "$(cat "$reconnects")" = 1 ]

# Watcher recovery increments reconnect counter and resets backoff
echo 0 > "$control"
run_watcher phy1-ap0 1
check active phy1-ap0
[ "$(cat "$reconnects")" = 2 ]
[ "$(cat "$backoff")" = 0 ]

# Bridge VLAN filtering rejected -> 5 consecutive hard failures trigger circuit-breaker fallback
echo 1 > phy1-ap0/master/bridge/vlan_filtering
for i in 1 2 3 4; do
    retry
    check vlan 0
    [ "$(cat "$failures")" = "$i" ]
done
retry
check fallback 0
[ "$(cat "$last_error")" = max_retries:bridge_vlan_filtering ]

# Watcher stays quiet in fallback without overwriting state
run_watcher phy1-ap0 1
check fallback 0

# Fixing VLAN and explicit reload clears fallback and restores active
echo 0 > phy1-ap0/master/bridge/vlan_filtering
start_service
check active phy1-ap0
[ "$(cat "$failures")" = 0 ]

# Switching AP + Dual-Band ("both") works cleanly
iface=phy0-ap0
start_service
check waiting 0
echo 3 > phy0-ap0/brport/state
retry
check active phy0-ap0
iface=both
start_service
check active "phy1-ap0 phy0-ap0"
echo "phy0-ap0 phy1-ap0" > "$control"
retry
check active "phy0-ap0 phy1-ap0"
stop_service
check stopped 0
start_service
check active "phy1-ap0 phy0-ap0"

# RC.7: the driver's selected names can survive a bridge state transition.
echo 4 > phy0-ap0/brport/state
run_watcher "phy1-ap0 phy0-ap0" 1
check waiting 0
echo 3 > phy0-ap0/brport/state
retry
check active "phy1-ap0 phy0-ap0"
mode=managed
run_watcher "phy1-ap0 phy0-ap0" 6
check waiting 0
[ "$(cat "$last_error")" = not_ap_mode ]
mode=AP
retry
echo 1 > phy1-ap0/master/bridge/vlan_filtering
run_watcher "phy1-ap0 phy0-ap0" 1
check vlan 0
echo 0 > phy1-ap0/master/bridge/vlan_filtering
retry
rm phy0-ap0/master/bridge/vlan_filtering
retry
check waiting 0
echo 0 > phy0-ap0/master/bridge/vlan_filtering
retry
check active "phy1-ap0 phy0-ap0"
(
    disable_whnat() { return 1; }
    echo 1 > phy0-ap0/master/bridge/vlan_filtering
    for i in 1 2 3 4 5; do retry; done
    check error "phy1-ap0 phy0-ap0"
    [ "$(cat "$last_error")" = disable_failed ]
    sqm=1
    retry
    check error "phy1-ap0 phy0-ap0"
    sqm=0 hw=0
    retry
    check error "phy1-ap0 phy0-ap0"
)
run_watcher "phy1-ap0 phy0-ap0" 1
check vlan 0
echo 0 > phy0-ap0/master/bridge/vlan_filtering
retry
check active "phy1-ap0 phy0-ap0"
on=0
start_service
retry 2>/dev/null
check disabled 0
[ ! -e "$target" ]
'''
with tempfile.TemporaryDirectory() as tmp:
    loop = (
        'run_watcher() (\n'
        'max_rounds="${2:-1}"\n'
        'round=0\n'
        'sleep() { round=$((round+1)); [ "$round" -le "$max_rounds" ]; }\n'
        + localize(watch).replace('/etc/init.d/vc220-whnat retry', 'retry')
        + '\n)\n'
    )
    sp.run(['sh'], text=True, input=shim + localize(init) + '\n' + loop + cases, cwd=tmp, check=True)

    # Test hotplug 98-vc220-whnat triggers for single AP and dual-band target
    hp_dir = Path(tmp) / 'hp'
    hp_dir.mkdir()
    (hp_dir / 'vc220-whnat.target').write_text('phy1-ap0 phy0-ap0\n')
    fake_init = hp_dir / 'fake_init'
    fake_init.write_text('#!/bin/sh\necho "$*" >> ./hp_calls\n')
    fake_init.chmod(0o755)
    hp_script = localize(hotplug).replace('/etc/init.d/vc220-whnat', str(fake_init)).replace(' &', '')
    sp.run(['sh'], cwd=hp_dir, env={'PATH': '/usr/bin:/bin', 'ACTION': 'add', 'DEVICENAME': 'eth0'}, input=hp_script, text=True, check=True)
    assert not (hp_dir / 'hp_calls').exists()
    sp.run(['sh'], cwd=hp_dir, env={'PATH': '/usr/bin:/bin', 'ACTION': 'add', 'DEVICENAME': 'phy0-ap0'}, input=hp_script, text=True, check=True)
    assert (hp_dir / 'hp_calls').read_text().strip() == 'retry'

print('WHNAT: boot off, triggers, SQM/firewall/VLAN guards, reconnects, backoff, fallback & hotplug OK')

# 3. Firewall uci-defaults preservation
defaults = (base / 'etc/uci-defaults/99-vc220-ppe-fw4').read_text(encoding='utf-8').split('# 3.', 1)[1]
defaults = defaults.split('\n', 1)[1]
uci = r'''
uci() {
    case "$2" in
        get) case "$3" in
            *.flow_offloading) [ -n "$sw" ] ;;
            *.flow_offloading_hw) [ -n "$hw" ] ;;
        esac ;;
        set|commit) echo "$2 $3" ;;
    esac
}
'''
for sw, hw in [('', ''), ('0', ''), ('1', ''), ('', '0'), ('1', '0'), ('1', '1')]:
    output = sp.check_output(['sh', '-c', f'sw={sw} hw={hw}\n' + uci + defaults], text=True)
    assert output.splitlines() == ([] if sw or hw else [
        'set firewall.@defaults[0].flow_offloading=1',
        'set firewall.@defaults[0].flow_offloading_hw=1', 'commit firewall'])
print('Firewall: fresh defaults and explicit software/hardware preferences OK')

# 4. rpcd ucode plugin test (when hostpkg/bin/ucode or system ucode is available)
ucode = (tree / 'staging_dir/hostpkg/bin/ucode') if tree else (Path(shutil.which('ucode')) if shutil.which('ucode') else None)
plugin = (base / 'usr/share/rpcd/ucode/vc220.uc').read_text(encoding='utf-8')
if ucode and ucode.exists():
    sp.run([ucode, '-'], input=plugin, text=True, check=True)

    def sample(files, tc_out=''):
        mock = (
            'const files = ' + json.dumps(files) + ';\n'
            'const tc_out = ' + json.dumps(tc_out) + ';\n'
            'function readfile(path) { return files[path]; }\n'
            'function popen(cmd) { return { read: () => tc_out, close: () => 0 }; }\n'
        )
        script = plugin.replace("import { readfile, popen } from 'fs';", mock)
        script = script.replace('return { vc220:', 'const api = { vc220:')
        script += '\nprint(sprintf("%J", api.vc220.status.call()));'
        return json.loads(sp.check_output([ucode, '-'], input=script, text=True))

    empty = sample({})
    assert empty['active'] == '' and empty['stats'] == {} and empty['cpu'] == {} and empty['wifi'] == {}
    assert empty['whnat'] == {'reconnects': 0, 'failures': 0, 'backoff': 0, 'last_error': ''}

    tc_sample = (
        'qdisc fq_codel 0: dev eth0 root refcnt 2 limit 10240p\n'
        ' Sent 1000 bytes 10 pkt (dropped 2, overlimits 0 requeues 1)\n'
        ' backlog 512b 1p requeues 1\n'
        'qdisc cake 8001: dev eth1 root refcnt 2\n'
        ' Sent 2000 bytes 20 pkt (dropped 5, overlimits 3 requeues 0)\n'
        ' backlog 0b 0p requeues 0\n'
    )
    data = sample({
        '/proc/stat': 'cpu  0 0 0 0 0 0 0 0\ncpu0  1 2 3 4 5 6 7 8 9 10\ncpu1 1 2 3 4 5 6 7 8\n',
        '/proc/uptime': '345.75 300.0\n',
        '/proc/meminfo': 'MemTotal:       122880 kB\nMemFree:         40000 kB\nMemAvailable:    81920 kB\n',
        '/proc/loadavg': '0.25 0.15 0.10 1/52 1234\n',
        '/proc/softirqs': '                    CPU0       CPU1\n      NET_TX:        100        200\n      NET_RX:       5000       9000\n',
        '/proc/net/softnet_stat': '00000100 00000002 00000003 0 0 0 0 0 0 00000010\n00000200 00000000 00000001 0 0 0 0 0 0 00000020\n',
        '/proc/interrupts': ' 22:       1000        500  en751221-intc  22  qdma0_rx\n 24:        300        200  en751221-intc  24  mt7615e\n',
        '/sys/kernel/debug/econet_eth_ppe/stats':
            'whnat_down     : -1\nwhnat_batches  : 4\nwhnat_completed: 0\nflow_add : 5000000000\n'
            'whnat_handed   : 5000000001\nwhnat_batched  : 13\nwhnat_lock_contended: 7\n'
            'whnat_direct   : 1\nwhnat_rcu      : 1\nwhnat_fastpath : 1\nwhnat_ipv6     : 0\nwhnat_down6    : 42\n'
            'cache_flush_timeout : 1\n'
            'cache_flush_batched : 19\ncache_flush_ns_total: 25000\ncache_flush_ns_max  : 8000\n'
            'bind_ok : abc\nprivate : 100\n',
        '/sys/module/econet_eth/parameters/rx_defer_irqs': '2\n',
        '/sys/module/econet_eth/parameters/rx_defer_ns': '20000\n',
        '/sys/class/net/phy1-ap0/statistics/tx_bytes': '9876543210\n',
        '/sys/class/net/phy0-ap0/statistics/tx_bytes': '123456\n',
        '/sys/kernel/debug/ieee80211/phy0/mt76/reset':
            '             TX hang: 1\n   TX DMA busy stuck: 0\n        Beacon stuck: 2\n            MCU hang: 0\n',
        '/sys/kernel/debug/ieee80211/phy0/mt76/xmit-queues':
            '     queue | hw-queued |      head |      tail |\n         0 |         0 |       226 |       226 |\n         5 |         1 |        19 |        18 |\n',
        '/sys/class/net/eth0/queues/rx-0/rps_cpus': '3\n',
        '/sys/class/net/eth0/queues/tx-0/byte_queue_limits/limit': '65536\n',
        '/sys/class/net/eth0/queues/tx-0/byte_queue_limits/limit_min': '32768\n',
        '/sys/class/net/eth0/queues/tx-0/byte_queue_limits/limit_max': '1879048192\n',
        '/sys/class/net/eth0/queues/tx-0/byte_queue_limits/inflight': '1514\n',
        '/sys/class/net/eth1/queues/tx-0/byte_queue_limits/limit': '3028\n',
        '/sys/class/net/eth1/queues/tx-0/byte_queue_limits/limit_min': '0\n',
        '/sys/class/net/eth1/queues/tx-0/byte_queue_limits/limit_max': '1879048192\n',
        '/sys/class/net/eth1/queues/tx-0/byte_queue_limits/inflight': '0\n',
        '/etc/config/sqm': "config queue 'eth1'\n\toption enabled '1'\n\toption interface 'eth1'\n",
        '/sys/class/net/eth0/device/whnat': 'phy1-ap0\n',
        '/var/run/vc220-whnat.state': 'active\n',
        '/var/run/vc220-whnat.target': 'phy1-ap0\n',
        '/var/run/vc220-whnat.reconnects': '3\n',
        '/var/run/vc220-whnat.failures': '0\n',
        '/var/run/vc220-whnat.backoff': '0\n',
        '/var/run/vc220-whnat.last_error': 'brport_not_forwarding\n',
    }, tc_sample)
    assert data['cpu'] == {c: {'total': 36, 'idle': 9, 'irq': 6, 'softirq': 7} for c in ('cpu0', 'cpu1')}
    assert data['stats'] == {
        'whnat_down': 4294967295, 'whnat_handed': 5000000001, 'whnat_batches': 4, 'whnat_completed': 0,
        'whnat_batched': 13, 'whnat_lock_contended': 7, 'whnat_direct': 1, 'whnat_rcu': 1,
        'whnat_fastpath': 1, 'whnat_ipv6': 0, 'whnat_down6': 42, 'flow_add': 5000000000,
        'cache_flush_timeout': 1, 'cache_flush_batched': 19,
        'cache_flush_ns_total': 25000, 'cache_flush_ns_max': 8000,
    }, data['stats']
    assert data['napi_defer'] == {'irqs': 2, 'ns': 20000}
    assert data['whnat'] == {'reconnects': 3, 'failures': 0, 'backoff': 0, 'last_error': 'brport_not_forwarding'}
    assert data['memory'] == {'total_kb': 122880, 'available_kb': 81920, 'used_kb': 40960}
    assert data['softirq'] == {'NET_TX': [100, 200], 'NET_RX': [5000, 9000]}
    assert data['softnet'][0]['processed'] == 256 and data['softnet'][0]['dropped'] == 2
    assert data['softnet'][0]['time_squeeze'] == 3 and data['softnet'][0]['received_rps'] == 16
    assert data['wifi_health']['phy0-ap0']['resets'] == {
        'tx_hang': 1, 'tx_dma_busy': 0, 'beacon_stuck': 2, 'mcu_hang': 0
    }
    assert data['wifi_health']['phy0-ap0']['queues'] == {'queues': 2, 'queued': 1, 'hw_queued': 1}
    assert data['latency']['eth0']['qdisc']['kind'] == 'fq_codel'
    assert data['latency']['eth1']['qdisc']['kind'] == 'cake' and data['latency']['eth1']['sqm'] is True
    assert data['latency']['eth1']['bql']['limit_min'] == 0
    print('rpcd: all RC.5 PPE, WHNAT, Wi-Fi reset, SoftIRQ, softnet, BQL & qdisc parsers OK')
else:
    print('rpcd: skipped host ucode execution (no ucode binary found outside build tree)')
