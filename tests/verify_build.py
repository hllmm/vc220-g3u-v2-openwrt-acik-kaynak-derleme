#!/usr/bin/env python3
"""Check a local VC220 build offline using OpenWrt's own unsquashfs4."""
import argparse
from pathlib import Path
import subprocess as sp
import lzma, re, struct, hashlib, sys, tempfile, zlib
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
                 'GENERIC_IRQ_IPI', 'SCHED_SMT', 'RPS', 'XPS'):
        assert 'CONFIG_'+flag+'=y' in flags, flag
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
    print('Dual VPE: kernel config, SMP and VEIC symbols, appended DTB and IPI map OK')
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

def cpio_files(buf):
    # OpenWrt embeds an uncompressed newc archive in the XZ kernel.
    pos = re.search(rb'070701[0-9A-Fa-f]{104}', buf).start()
    files = {}
    while True:
        assert buf[pos:pos+6] == b'070701', pos
        size = int(buf[pos+54:pos+62], 16)
        n = int(buf[pos+94:pos+102], 16)
        pos += 110
        assert n > 0 and buf[pos+n-1] == 0
        name = buf[pos:pos+n-1].decode().removeprefix('./')
        if name == 'TRAILER!!!':
            return files
        pos = (pos+n+3) & ~3
        assert pos+size <= len(buf)
        files[name] = buf[pos:pos+size]
        pos = (pos+size+3) & ~3

k = unpack_linux(kernel)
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
    assert b'network.@globals[0].packet_steering=2' in extract('-cat',defaults)
    whnat = (ow/'package/kernel/econet-eth/patches/09-econet-eth-whnat.patch').is_file()
    eth_module = 'lib/modules/6.18.39/econet-eth.ko'
    if whnat:
        ethernet = extract('-cat', eth_module)
        # On this MIPS target a side effect inside net_xmit_eval() generated
        # two separate calls with the same skb. Check what was actually packed.
        ko_path = Path(temp) / 'econet-eth.ko'
        ko_path.write_bytes(ethernet)
        reloc = sp.check_output(['readelf', '-Wr', ko_path], text=True)
        calls = re.findall(r'\bR_MIPS_26\s+\w+\s+__dev_queue_xmit\b', reloc)
        assert len(calls) == 1, f'expected one Wi-Fi TX call site, got {len(calls)}'
        print('MIPS econet-eth.ko: single Wi-Fi TX call site OK')
        for marker in (b'whnat_down ', b'whnat_handed ', b'whnat_completed:',
                       b'whnat=up', b'whnat=down', b'parmtype=whnat_qdma:bool',
                       b'check_skip '):
            assert marker in ethernet, marker
        autoload = extract('-cat', 'etc/modules.d/90-econet-eth').strip()
        assert autoload == b'econet-eth ppe_enable=1', autoload
        assert b'whnat' not in extract('-cat', 'etc/uci-defaults/99-vc220-ppe-fw4')
        print('WHNAT counters, FOE direction labels and opt-in module defaults OK')
    for p in ['sbin/vc220-check']+['lib/modules/6.18.39/'+m+'.ko' for m in mods]:
        b=extract('-cat',p)
        assert b[:6]==b'\x7fELF\x01\x02' and b[18:20]==b'\x00\x08',p
        if p.endswith('.ko'): assert b'vermagic=6.18.39' in b,p
    print('Big-endian MIPS ELFs, module versions and embedded scripts OK')
    if opts.initramfs:
        image = opts.initramfs.read_bytes()
        assert opts.dual_vpe and image.endswith(dtb)
        ram_kernel = unpack_linux(image)
        assert b'en751221_init_secondary' in ram_kernel and b'econet_cpu_dispatch1' in ram_kernel
        ram = cpio_files(ram_kernel)
        assert 'init' in ram
        if whnat:
            assert ram[eth_module] == ethernet, 'WHNAT module differs in RAM image'
        for name in ('sbin/vc220-check','sbin/vc220-wan','etc/board.d/02_network',defaults):
            assert ram[name] == extract('-cat',name), name
        for mod in ('econet-eth','mt7603e','mt7615e','ecnt_dmt_612','econet_ptm'):
            name = 'lib/modules/6.18.39/'+mod+'.ko'
            assert (name in ram) == (name in files), name
            if name in ram:
                assert b'vermagic=6.18.39' in ram[name], name
        print('RAM image: DTB, secondary startup, CPIO, network defaults and modules OK')
