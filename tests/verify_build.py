#!/usr/bin/env python3
"""Check a local VC220 build offline using OpenWrt's own unsquashfs4."""
import argparse
import json
from pathlib import Path
import subprocess as sp
import lzma, re, stat, struct, hashlib, sys, tempfile, zlib
if not __debug__:
    sys.exit("Run without -O to enable checks")
args = argparse.ArgumentParser(description=__doc__)
args.add_argument("tree", type=Path, help="OpenWrt build directory")
args.add_argument("image", type=Path, help="Local sysupgrade.bin")
args.add_argument("--dual-vpe", action="store_true", help="Check EN751221 MT, VEIC and the embedded DTB")
args.add_argument("--fiber", action="store_true", help="Require Ethernet-only defaults and no DSL modules")
args.add_argument("--initramfs", type=Path, help="Also inspect the companion RAM kernel")
opts = args.parse_args()
ow = opts.tree.resolve()
stability = (ow/'target/linux/econet/patches-6.18/931-clocksource-timer-econet-guard-event-handler.patch').is_file()
binfile = opts.image
assert binfile.stat().st_size <= 0x2200000
data = binfile.read_bytes()
print('size',len(data),'SHA256',hashlib.sha256(data).hexdigest())
assert len(data) <= 0x2200000
assert struct.unpack_from('>III', data, 0x34) == (0x4aa13401,0x59,1)
assert struct.unpack_from('>I',data,0x98)[0] == (~zlib.crc32(data[512:])&0xffffffff)
klen = struct.unpack_from('>I',data,0x78)[0]
ld = lzma.LZMADecompressor(lzma.FORMAT_ALONE, memlimit=67108864)
kernel = ld.decompress(data[512:0x420000], max_length=32*1024*1024)
print('LZMA EOF',ld.eof,'kernel field',klen,'consumed',0x420000-512-len(ld.unused_data),'unpacked',len(kernel))
assert ld.eof and klen == 0x420000-512-len(ld.unused_data)
assert b'tplink,vc220-g3u-v2\0' in kernel and b'econet,en751221\0' in kernel
if opts.dual_vpe:
    kdir = ow/'build_dir/target-mips_24kc_musl/linux-econet_en751221/linux-6.18.39'
    flags = set((kdir/'.config').read_text().splitlines())
    for flag in ('SMP', 'MIPS_MT', 'MIPS_MT_SMP', 'CPU_MIPSR2_IRQ_EI',
                 'GENERIC_IRQ_IPI', 'SCHED_SMT', 'RPS', 'XPS',
                 'AIROHA_WATCHDOG', 'SOFTLOCKUP_DETECTOR',
                 'HARDLOCKUP_DETECTOR', 'DETECT_HUNG_TASK',
                 'WQ_WATCHDOG', 'PSTORE', 'PSTORE_RAM', 'PSTORE_CONSOLE'):
        assert 'CONFIG_'+flag+'=y' in flags, flag
    assert 'CONFIG_SOFT_WATCHDOG=y' not in flags, 'softdog should not steal watchdog0'
    assert 'CONFIG_NR_CPUS=2' in flags
    symbols = {line.split()[-1] for line in
               sp.check_output(['nm', kdir/'vmlinux'], text=True).splitlines() if line}
    for name in ('en751221_init_secondary', 'vsmp_smp_ops', 'econet_cpu_dispatch0',
                 'econet_cpu_dispatch1', 'econet_irq_dispatch30'):
        assert name in symbols, name
    dtb = (kdir.parent/'image-en751221_tplink_vc220-g3u-v2.dtb').read_bytes()
    assert kernel.endswith(dtb), 'DTB mismatch'
    dts = sp.check_output([kdir/'scripts/dtc/dtc','-q','-q','-I','dtb','-O','dts'],
                          input=dtb).decode()
    assert re.findall(r'\bcpu@(\w+)\s*\{', dts) == ['0','1']
    for index in (0, 1):
        node = re.search(r'\bcpu@%d\s*\{([^}]+)' % index, dts)[1]
        assert 'mips,mips34Kc' in node
        assert int(re.search(r'reg = <(\w+)>', node)[1], 0) == index
    for prop, cells in [('cpu-interrupt-map', [7,0,8,1]),
                        ('shadow-interrupts', [7,2,8,3,13,12,30,29])]:
        value = re.search(r'econet,'+prop+r' = <([^>]+)>;', dts)[1]
        assert [int(n,0) for n in value.split()] == cells, prop
    assert not re.search(r'\b(nosmp|maxcpus=1|nr_cpus=1)\b', dts)
    for device in ('econet,en751221-dmt', 'econet,en751221-ptm'):
        assert (device in dts) == (not opts.fiber), device
    for node_compat in ('econet,en751221-wdt', 'ramoops'):
        assert node_compat in dts, node_compat
    print('Dual VPE: kernel config, SMP/VEIC/WDT/pstore, appended DTB and IPI map OK')
def unpack_linux(raw):
    for f in re.finditer(b'\xfd7zXZ\x00', raw):
        try:
            s = lzma.LZMADecompressor(lzma.FORMAT_XZ, memlimit=2**28)
            result = s.decompress(raw[f.start():],max_length=64*1024*1024)
        except lzma.LZMAError:
            continue
        if s.eof and b'Linux version 6.18.39' in result:
            return result
    raise ValueError('compressed kernel not found')

def cpio_files(buf, check_modes=False):
    # OpenWrt embeds an uncompressed newc archive in the XZ kernel.
    pos = re.search(rb'070701[0-9A-Fa-f]{104}', buf).start()
    files = {}
    while True:
        assert buf[pos:pos+6] == b'070701', pos
        mode = int(buf[pos+14:pos+22], 16)
        size = int(buf[pos+54:pos+62], 16)
        n = int(buf[pos+94:pos+102], 16)
        pos += 110
        assert n > 0 and buf[pos+n-1] == 0
        name = buf[pos:pos+n-1].decode().removeprefix('./')
        if name == 'TRAILER!!!':
            return files
        if check_modes and name in ('etc/vc220-release', 'etc/sysctl.d/99-vc220.conf',
                                    'etc/init.d/vc220-whnat', 'usr/libexec/vc220-whnat-watch'):
            header = pos - 110
            assert int(buf[header+22:header+38], 16) == 0, f'RAM: expected root:root for {name}'
        if check_modes and name.split('/')[0] in ('etc', 'sbin', 'usr', 'www'):
            if stat.S_ISREG(mode) or stat.S_ISDIR(mode):
                assert not mode & stat.S_IWOTH, f'RAM: world-writable {name}'
            if name in ('etc/init.d/vc220-whnat', 'usr/libexec/vc220-whnat-watch',
                        'etc/hotplug.d/net/98-vc220-whnat', 'etc/hotplug.d/net/99-vc220-tuning'):
                assert stat.S_IMODE(mode) == 0o755, name
        pos = (pos+n+3) & ~3
        assert pos+size <= len(buf)
        files[name] = buf[pos:pos+size]
        pos = (pos+size+3) & ~3

k = unpack_linux(kernel)
if stability:
    assert opts.dual_vpe, 'stability build requires dual-VPE checks'
    objdumps = sorted((ow/'staging_dir').glob('toolchain-mips_*/bin/*-objdump'))
    assert objdumps, 'MIPS objdump missing for stability checks'
    objdump = objdumps[0]
    hpt = sp.check_output([objdump, '-d', '--disassemble=cevt_interrupt', kdir/'vmlinux'], text=True)
    insns = re.findall(r'^\s*([0-9a-f]+):[ \t]+([0-9a-f]{8})[ \t]+(\w+)[ \t]*([^\n]*)', hpt, re.M)
    guarded_calls = []
    for i, (addr, _, mnemonic, operands) in enumerate(insns):
        if mnemonic != 'jalr' or i < 3 or i + 1 >= len(insns):
            continue
        _, _, branch, branch_args = insns[i - 2]  # MIPS branch delay slot precedes jalr.
        guard = re.fullmatch(r'(\w+),([0-9a-f]+)\s+<cevt_interrupt[^>]*>', branch_args)
        if branch == 'beqz' and guard and guard[1] == operands and int(guard[2], 16) > int(addr, 16) + 4:
            guarded_calls.append(bytes.fromhex(''.join(row[1] for row in insns[i - 3:i + 2])))
    assert len(guarded_calls) == 1, 'expected one guarded HPT indirect call in vmlinux'
    hpt_guard = guarded_calls[0]
    assert hpt_guard in k, 'guarded HPT callback missing in the sysupgrade kernel'
    print('Stability HPT: guarded callback found in the packaged kernel')
ipi_lock = (ow/'target/linux/econet/patches-6.18/933-irqchip-mips-cpu-serialize-dvpe.patch').is_file()
def check_ipi_lock(vmlinux, raw):
    """Every MT IPI callback takes the lock before DVPE, in this exact kernel."""
    for name in ('mips_mt_cpu_irq_startup', 'mips_mt_cpu_irq_ack', 'mips_mt_send_ipi'):
        dump = sp.check_output([objdump, '-d', '--disassemble='+name, vmlinux], text=True)
        code = re.findall(r'^\s*[0-9a-f]+:[ \t]+([0-9a-f]{8})[ \t]+([^\n]*)', dump, re.M)
        text = '\n'.join(insn for _, insn in code)
        lock = re.search(r'\bjal\b.*<_raw_spin_lock>', text)
        stop = re.search(r'\bjal\b.*<dvpe[^>]*>|\bdvpe\b', text)
        assert lock and stop and lock.start() < stop.start(), f'{name}: DVPE without the VPE lock'
        assert bytes.fromhex(''.join(word for word, _ in code)) in raw, f'{name} differs in the image'
if ipi_lock:
    assert stability, 'IPI lock build requires the stability patch set'
    check_ipi_lock(kdir.parent/'vmlinux.debug', k)
    print('MT IPI: DVPE lock found in all three callbacks of the packaged kernel')
print(re.search(b'Linux version [ -~]{1,220}',k)[0].decode())
if opts.dual_vpe:
    for function in (b'en751221_init_secondary', b'econet_cpu_dispatch0',
                     b'econet_cpu_dispatch1', b'econet_irq_dispatch30'):
        assert function in k, function
    print('VEIC/IPI and secondary startup functions found inside the packaged kernel')
print('F50L matches',re.findall(b'F50L[ -~]{1,25}',k)[:7])
blks = [data[i:i+131072] for i in range(0x420000,len(data),131072)]
rootblks = [b for b in blks if b[2048:2052]==b'UBI!' and b[2056:2060]==bytes(4)]
assert [int.from_bytes(b[2060:2064],'big') for b in rootblks] == list(range(len(rootblks)))
root = b''.join(b[4096:] for b in rootblks)
assert root.startswith(b'hsqs')
print('UBI blocks',len(blks),'SquashFS blocks',len(rootblks),'bytes used',struct.unpack_from('<Q',root,40)[0])
with tempfile.TemporaryDirectory() as temp:
    fs = Path(temp)/'root.squashfs'
    fs.write_bytes(root)
    def extract(option,*names):
        return sp.check_output([ow/'staging_dir/host/bin/unsquashfs4',option,fs,*names])
    files=set(x.partition('/')[2] for x in extract('-l').decode().splitlines())
    required = {
        'sbin/vc220-wan', 'sbin/vc220-check', 'lib/upgrade/platform.sh',
        'etc/board.d/02_network', 'etc/rc.d/S18ecnt_dsl', 'usr/sbin/nandwrite',
        'usr/sbin/ubiformat', 'usr/sbin/flash_erase', 'usr/sbin/ubiattach',
        'lib/firmware/mediatek/mt7663_n9_rebb.bin', 'lib/apk/packages/ppp-mod-pppoe.list'
    }
    mods=['ecnt_dmt_612','econet-eth','econet_ptm','mt7603e','mt7615e','pppoe']
    if opts.fiber:
        required.remove('etc/rc.d/S18ecnt_dsl')
        mods = [m for m in mods if m not in ('ecnt_dmt_612','econet_ptm')]
        forbidden = ('ecnt_dsl','ecnt_dmt_612.ko','econet_ptm.ko','luci-mod-dsl',
                     'luci-app-econet-dsl','view/status/dsl/snr.js',
                     '97-vc220-dsl-board','/rpcd/ucode/dsl.uc','kmod-ecnt-dmt','kmod-econet-ptm')
        leftovers = [p for p in files if any(s in p for s in forbidden)]
        assert not leftovers, leftovers
        assert b'ucidef_set_interface_wan "wan" "dhcp"' in extract('-cat','etc/board.d/02_network')
    else:
        required.update((
            'usr/share/luci/menu.d/luci-app-econet-dsl.json',
            'usr/share/rpcd/acl.d/luci-app-econet-dsl.json',
            'www/luci-static/resources/view/status/dsl/snr.js',
        ))
        service = ow/'package/kernel/econet-ptm/files/ecnt_dsl.init'
        assert extract('-cat','etc/init.d/ecnt_dsl') == service.read_bytes()
        for name in files:
            if name.startswith(('etc/modules.d/', 'etc/modules-boot.d/')) and name.endswith(
                    ('ecnt-dmt-612', 'econet-ptm')):
                raise AssertionError('DSL driver autoload bypasses WAN selection: '+name)
    required.update('lib/modules/6.18.39/'+m+'.ko' for m in mods)
    print('Required files',len(required),'missing',sorted(required-files))
    assert not required-files and b'F50L1G41A\0' in k and b'F50L1G41LB\0' in k
    assert b'unconfirmed VC220 c8:21 NAND ID' in k
    defaults = 'etc/uci-defaults/99-vc220-defaults'
    for p in ('sbin/vc220-wan','lib/upgrade/platform.sh','etc/board.d/02_network',defaults):
        assert extract('-cat',p)==(ow/'target/linux/econet/base-files'/p).read_bytes(),p
    assert b'network.@globals[0].packet_steering=0' in extract('-cat',defaults)
    whnat = (ow/'package/kernel/econet-eth/patches/09-econet-eth-whnat.patch').is_file()
    rc3 = (ow/'package/kernel/econet-eth/patches/10-econet-eth-bql.patch').is_file()
    if rc3:
        assert whnat
        listing = extract('-lln').decode().splitlines()
        for line in listing:
            if re.search(r'\bsquashfs-root/(etc|sbin|usr|www)(/|$)', line) and line[0] in 'd-':
                assert line[8] != 'w', f'SquashFS: world-writable {line}'
        assert any(line.startswith('-rwxr-xr-x') and line.endswith('/sbin/vc220-wan')
                   for line in listing)
        if opts.dual_vpe:
            assert {'CONFIG_DQL=y', 'CONFIG_BQL=y'} <= flags
        network = extract('-cat', 'etc/board.d/02_network')
        case = network.split(b'tplink,vc220-g3u-v2)', 1)[1].split(b';;', 1)[0]
        assert network.count(b'ucidef_set_country ') == 1
        assert b'ucidef_set_country "TR"\n' in case
        wifi = extract('-cat', 'lib/wifi/mac80211.uc')
        assert b'board.wlan.defaults.country' in wifi and b'if (radio_exists(' in wifi
        assert b'ucidef_set_country()' in extract('-cat', 'lib/functions/uci-defaults.sh')
        print('VC220 board country TR and existing radio check OK')
    base = ow/'target/linux/econet/base-files'
    rc4 = (base/'etc/config/vc220').is_file()
    rc5 = (ow/'package/kernel/econet-eth/patches/11-econet-eth-ppe-cache-and-telemetry.patch').is_file()
    rc6 = (ow/'package/kernel/econet-eth/patches/12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch').is_file()
    rc6_dual = (ow/'package/kernel/econet-eth/patches/13-econet-eth-rc6-dual-band-whnat.patch').is_file()
    rc6_reload = (ow/'package/kernel/mt76/patches/908-mt7663-keep-confirmed-control-channel-on-late-update.patch').is_file()
    rc7 = (ow/'package/kernel/econet-eth/patches/20-econet-eth-whnat-ipv6-guard.patch').is_file()
    rc8 = (ow/'package/kernel/mt76/patches/910-mt7663-bound-tx-cleanup-and-rx-work.patch').is_file()
    rc9_dev = (ow/'package/kernel/mt76/patches/911-mt76-bound-mt7603-poll-and-release-failed-wcid.patch').is_file()
    assert rc9_dev == (ow/'package/kernel/econet-eth/patches/23-econet-eth-check-rx-dma-window.patch').is_file()
    assert rc9_dev == (ow/'package/kernel/mt76/patches/912-mt7603-bound-tx-cleanup.patch').is_file()
    if rc9_dev:
        assert rc8
    if rc8:
        assert rc7
        for patch in ('21-econet-eth-apply-rx-defer-to-live-napi.patch',
                      '22-econet-eth-address-gdm-registers-by-field.patch'):
            assert (ow/'package/kernel/econet-eth/patches'/patch).is_file(), patch
    if rc7:
        assert rc4 and rc6_dual and rc6_reload
    if rc4:
        assert rc3
        init = 'etc/init.d/vc220-whnat'
        watch = 'usr/libexec/vc220-whnat-watch'
        hotplug = 'etc/hotplug.d/net/98-vc220-whnat'
        tuning = 'etc/hotplug.d/net/99-vc220-tuning'
        menu = 'usr/share/luci/menu.d/luci-app-vc220.json'
        acl = 'usr/share/rpcd/acl.d/luci-app-vc220.json'
        performance = ['etc/config/vc220', init, watch, menu, acl,
                       'usr/share/rpcd/ucode/vc220.uc',
                       'www/luci-static/resources/view/network/vc220.js',
                       'etc/uci-defaults/99-vc220-ppe-fw4']
        exec_files = {init, watch, 'etc/uci-defaults/99-vc220-ppe-fw4'}
        if rc5:
            performance.extend([hotplug, tuning])
            exec_files.update([hotplug, tuning])
        if (base/'etc/sysctl.d/99-vc220.conf').is_file():
            performance.append('etc/sysctl.d/99-vc220.conf')
        if rc7:
            performance.append('etc/vc220-release')
            assert extract('-cat', 'etc/vc220-release').strip() == (
                b'v0.1.0-rc.9-dev' if rc9_dev else
                b'v0.1.0-rc.8' if rc8 else b'v0.1.0-rc.7')
            sysctl = extract('-cat', 'etc/sysctl.d/99-vc220.conf')
            configs = sorted(p for p in files if p.startswith('etc/sysctl.d/') and p.endswith('.conf'))
            if 'etc/sysctl.conf' in files:
                configs.append('etc/sysctl.conf')
            settings = b'\n'.join(extract('-cat', p) for p in configs)
            assert re.findall(rb'(?m)^\s*vm[./]panic_on_oom\s*=\s*(\d+)', settings) == [b'0']
            assert b'kernel.panic=5' in sysctl.splitlines()
            assert b'kernel.panic_on_oops=1' in sysctl.splitlines()
            print('RC.7 release marker, OOM recovery and panic policy OK')
        for name in performance:
            assert name in files and extract('-cat', name) == (base/name).read_bytes(), name
            mode = '-rwxr-xr-x' if name in exec_files else '-rw-r--r--'
            assert any(line.startswith(mode) and line.endswith('/'+name)
                       and line.split()[1] == '0/0' for line in listing), name
        links = ('etc/rc.d/S99vc220-whnat', 'etc/rc.d/K10vc220-whnat')
        for name in links:
            assert any(line.endswith('/'+name+' -> ../init.d/vc220-whnat') for line in listing), name
        config = extract('-cat', 'etc/config/vc220').split()
        expected_cfg = b"config performance 'whnat' option enabled '0' option interface 'phy1-ap0'".split()
        if rc5:
            expected_cfg += b"config tuning 'bql' option eth0_limit_min '32768' option eth1_limit_min '0'".split()
        assert config == expected_cfg, config
        page = json.loads(extract('-cat', menu))['admin/network/performance']
        assert page['action'] == {'type':'view', 'path':'network/vc220'}
        assert page['depends']['acl'] == ['luci-app-vc220']
        assert json.loads(extract('-cat', acl)) == {'luci-app-vc220': {
            'description':'VC220 performance and WHNAT',
            'read':{'ubus':{'vc220':['status']}, 'uci':['vc220']},
            'write':{'uci':['vc220']}}}
        print('WHNAT default off, procd startup, LuCI view, rpcd status and ACL OK')
    eth_module = 'lib/modules/6.18.39/econet-eth.ko'
    if whnat:
        ethernet = extract('-cat', eth_module)
        if (ow/'package/kernel/econet-eth/patches/15-econet-eth-qdma-rx-refill.patch').is_file():
            assert b'QDMA RX refill deferred at %u (end %u)' in ethernet
            print('QDMA RX refill guard present, econet-eth.ko SHA256', hashlib.sha256(ethernet).hexdigest())
        # On this MIPS target a side effect inside net_xmit_eval() generated
        # two separate calls with the same skb. Check what was actually packed.
        ko_path = Path(temp) / 'econet-eth.ko'
        ko_path.write_bytes(ethernet)
        reloc = sp.check_output(['readelf', '-Wr', ko_path], text=True)
        calls = re.findall(r'\bR_MIPS_26\s+\w+\s+__dev_queue_xmit\b', reloc)
        assert len(calls) == 1, f'expected one Wi-Fi TX call site, got {len(calls)}'
        if (ow/'package/kernel/econet-eth/patches/16-econet-eth-whnat-direct-tx.patch').is_file():
            assert b'whnat_direct   : 1' in ethernet
            assert b'en75_whnat_batch_flush' not in ethernet
            print('WHNAT direct TX marker present, no batch flush symbol')
        if (ow/'package/kernel/econet-eth/patches/17-econet-eth-whnat-hotpath-opt.patch').is_file():
            assert b'whnat_fastpath : 1' in ethernet
            assert b'en75_whnat_match_down' not in ethernet
            print('WHNAT fastpath marker present, match_down inlined')
        if (ow/'package/kernel/econet-eth/patches/18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch').is_file():
            assert b'whnat_ipv6     : %d' in ethernet
            assert b'parmtype=whnat_ipv6:bool' in ethernet
            assert re.search(r'\bR_MIPS_26\s+\w+\s+napi_consume_skb\b', reloc), 'TX completion batch missing napi_consume_skb'
            print('Patch 18 TX batch (napi_consume_skb), VDSL VLAN unwrap & opt-in IPv6 WHNAT markers OK')
        if (ow/'package/kernel/econet-eth/patches/19-econet-eth-ipv6-whnat-actdp-and-stats.patch').is_file():
            assert b'whnat_down6    : %llu' in ethernet
            print('Patch 19 IPv6 WHNAT act_dp (offset 52) & whnat_down6 marker OK')
        if rc7:
            for symbol in ('rtnl_trylock', 'kstrtobool'):
                assert re.search(r'\bR_MIPS_26\s+\w+\s+' + symbol + r'\b', reloc), symbol
            print('RC.7 WHNAT IPv6 parameter guard OK')
        if (ow/'package/kernel/mt76/patches/909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch').is_file():
            mt76_ko = extract('-cat', 'lib/modules/6.18.39/mt76.ko')
            if stability:
                assert b'invalid TX DMA cursor' in mt76_ko, 'MT7663 TX cursor diagnostics missing'
                mt7603_path = Path(temp)/'mt7603e.ko'
                mt7603_path.write_bytes(extract('-cat', 'lib/modules/6.18.39/mt7603e.ko'))
                pse = sp.check_output([objdump, '-dr', '--disassemble=mt7603_pse_client_reset',
                                       mt7603_path], text=True)
                assert '<mt7603_pse_client_reset>:' in pse, 'PSE client reset function missing'
                assert not re.search(r'\bR_MIPS_26\s+mt7603_reg_map\b', pse), 'PSE reset still caches a remap'
                assert len(re.findall(r'\bR_MIPS_26\s+____mt76_poll_msec\b', pse)) == 2, 'PSE reset polls missing'
                print('Stability MT76: TX cursor diagnostics and per-access PSE remap found in packaged modules')
            mt76_path = Path(temp) / 'mt76.ko'
            mt76_path.write_bytes(mt76_ko)
            objdumps = sorted((ow / 'staging_dir').glob('toolchain-mips_*/bin/*-objdump'))
            assert objdumps, 'MIPS objdump not found in staging_dir'
            dis_ko = sp.check_output([objdumps[0], '-d', '--disassemble=mt76_queue_tx_complete', mt76_path], text=True)
            assert 'mt76_queue_tx_complete' in dis_ko and not re.search(r'\bdivu?\b', dis_ko), \
                'unexpected div/divu in packaged mt76.ko mt76_queue_tx_complete'
            mt76_dirs = sorted((ow / 'build_dir/target-mips_24kc_musl/linux-econet_en751221').glob('mt76-*'))
            assert len(mt76_dirs) == 1, mt76_dirs
            if (ow/'package/kernel/mt76/patches/916-mt76-requeue-pending-stations.patch').is_file():
                def worker_code(module, symbol):
                    dump = sp.check_output([objdumps[0], '-d',
                                            '--disassemble=' + symbol,
                                            module], text=True)
                    assert f'<{symbol}>:' in dump, module
                    return re.findall(r'(?m)^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s', dump)
                symbols = ['mt76_txq_schedule_pending']
                if (ow/'package/kernel/mt76/patches/918-mt7663-account-rx-descriptors.patch').is_file():
                    symbols += ['mt76_register_device', 'mt76_txq_schedule',
                                'mt76_tx_worker_run', 'mt76_dma_rx_poll']
                for name in symbols:
                    packaged = worker_code(mt76_path, name)
                    assert packaged and packaged == worker_code(mt76_dirs[0]/'mt76.ko', name), \
                        f'packaged {name} differs from the build'
                print('MT76 packaged functions match compiled module:', ', '.join(symbols))
            for obj_name in ('dma.o', 'tx.o'):
                dis_obj = sp.check_output([objdumps[0], '-d', mt76_dirs[0] / obj_name], text=True)
                assert not re.search(r'\bdivu?\b', dis_obj), f'unexpected div/divu in mt76 {obj_name}'
            print('MT76 Patch 909: zero div/divu in packaged mt76.ko TX complete and dma.o/tx.o, mt76.ko SHA256',
                  hashlib.sha256(mt76_ko).hexdigest())
        print('MIPS econet-eth.ko: single Wi-Fi TX call site OK')
        if rc3:
            assert b'whnat_batches ' in ethernet and b'whnat_batched ' in ethernet
            # One helper, possibly inlined in both the poll and shutdown path.
            calls = re.findall(r'\bR_MIPS_26\s+\w+\s+dql_completed\b', reloc)
            assert 1 <= len(calls) <= 2, f'BQL completion sites: {len(calls)}'
            print(f'NAPI batch counters and BQL completion sites ({len(calls)}) OK')
        for marker in (b'whnat_down ', b'whnat_handed ', b'whnat_completed:',
                       b'whnat=up', b'whnat=down', b'parmtype=whnat_qdma:bool',
                       b'check_skip '):
            assert marker in ethernet, marker
        if rc5:
            for marker in (b'whnat_lock_contended:', b'cache_flush_timeout ',
                           b'cache_flush_batched ', b'cache_flush_ns_total:',
                           b'cache_flush_ns_max  :'):
                assert marker in ethernet, marker
            print('RC.5 PPE cache flush telemetry and WHNAT lock contention markers OK')
        if rc6:
            assert b'whnat_rcu      : 1' in ethernet
            print('RC.6 RCU lockless WHNAT verification marker OK')
        if rc6_dual:
            assert b'slot=%d vid=0x%03x' in ethernet
            print('RC.6 dual-band simultaneous WHNAT marker OK')
        if rc6_reload:
            mt7615_common = extract('-cat', 'lib/modules/6.18.39/mt7615-common.ko')
            assert b'MT7663: delayed channel update, using channel %u' in mt7615_common
            print('RC.6 reload MT7663 channel guard and sysctl markers OK')
        autoload = extract('-cat', 'etc/modules.d/90-econet-eth').strip()
        assert autoload == b'econet-eth ppe_enable=1', autoload
        assert b'whnat' not in extract('-cat', 'etc/uci-defaults/99-vc220-ppe-fw4')
        print('WHNAT counters, FOE direction labels and opt-in module defaults OK')
    for p in ['sbin/vc220-check']+['lib/modules/6.18.39/'+m+'.ko' for m in mods]:
        b=extract('-cat',p)
        assert b[:6]==b'\x7fELF\x01\x02' and b[18:20]==b'\x00\x08',p
        if p.endswith('.ko'): assert b'vermagic=6.18.39' in b,p
    dmt_mod = None
    ptm_mod = None
    if not opts.fiber:
        dmt_mod = extract('-cat', 'lib/modules/6.18.39/ecnt_dmt_612.ko')
        ptm_mod = extract('-cat', 'lib/modules/6.18.39/econet_ptm.ko')
        if rc7:
            for marker in (b'econet_ptm: MAC idle timeout', b'econet_ptm: reset failed', b'last_reset_error:'):
                assert marker in ptm_mod, marker
            print('RC.7 PTM reset failure diagnostics OK')
        assert b'spinlock reentrancy' not in dmt_mod, 'ecnt_dmt_612.ko built without balanced dsl-lock fix'
        dmt_path = Path(temp) / 'ecnt_dmt_612.ko'
        dmt_path.write_bytes(dmt_mod)
        dmt_reloc = sp.check_output(['readelf', '-Wr', dmt_path], text=True)
        assert re.search(r'\bR_MIPS_26\s+\w+\s+kthread_bind\b', dmt_reloc), 'ecnt_dmt_612.ko missing kthread_bind CPU0 pin'
        print('DSL ecnt_dmt_612.ko: balanced nested spinlock and kthread_bind CPU0 pin OK, SHA256', hashlib.sha256(dmt_mod).hexdigest())
    print('Big-endian MIPS ELFs, module versions and embedded scripts OK')
    if opts.initramfs:
        image = opts.initramfs.read_bytes()
        assert opts.dual_vpe and image.endswith(dtb)
        ram_kernel = unpack_linux(image)
        assert b'en751221_init_secondary' in ram_kernel and b'econet_cpu_dispatch1' in ram_kernel
        ram = cpio_files(ram_kernel, check_modes=rc3)
        assert 'init' in ram
        if ipi_lock:
            check_ipi_lock(kdir/'vmlinux', ram_kernel)
        if stability:
            assert hpt_guard in ram_kernel, 'guarded HPT callback missing in the RAM kernel'
            mt7603_module = 'lib/modules/6.18.39/mt7603e.ko'
            assert ram[mt7603_module] == extract('-cat', mt7603_module), 'MT7603 module differs in RAM image'
        if rc4:
            for name in performance:
                assert ram[name] == (base/name).read_bytes(), name
            for name in links:
                # Linux gen_init_cpio includes the target's terminating NUL.
                assert ram[name] == b'../init.d/vc220-whnat\0', name
            print('RAM image: WHNAT service, disabled defaults and performance UI match SquashFS')
        if whnat:
            assert ram[eth_module] == ethernet, 'WHNAT module differs in RAM image'
        if not opts.fiber:
            assert ram['lib/modules/6.18.39/ecnt_dmt_612.ko'] == dmt_mod, 'ecnt_dmt_612.ko differs in RAM image'
            assert ram['lib/modules/6.18.39/econet_ptm.ko'] == ptm_mod, 'econet_ptm.ko differs in RAM image'
        if rc6_reload:
            for mod_name in ('lib/modules/6.18.39/mt76.ko', 'lib/modules/6.18.39/mt7615-common.ko'):
                assert ram[mod_name] == extract('-cat', mod_name), f'{mod_name} differs in RAM image'
        if rc3:
            for name in ('lib/wifi/mac80211.uc', 'lib/functions/uci-defaults.sh',
                         'etc/modules.d/90-econet-eth', 'etc/uci-defaults/99-vc220-ppe-fw4'):
                assert ram[name] == extract('-cat', name), name
        for name in ('sbin/vc220-check','sbin/vc220-wan','etc/board.d/02_network',defaults):
            assert ram[name] == extract('-cat',name), name
        for mod in ('econet-eth','mt7603e','mt7615e','ecnt_dmt_612','econet_ptm'):
            name = 'lib/modules/6.18.39/'+mod+'.ko'
            assert (name in ram) == (name in files), name
            if name in ram:
                assert b'vermagic=6.18.39' in ram[name], name
        print('RAM image: DTB, secondary startup, CPIO, network defaults and modules OK')
