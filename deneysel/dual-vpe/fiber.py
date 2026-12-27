#!/usr/bin/env python3
"""Apply the DSL-free profile only to a separate VC220 VPE build tree."""
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
soc = root/'target/linux/econet'
base = soc/'base-files'
if not (soc/'patches-6.18/924-en751221-vsmp.patch').is_file():
    sys.exit("Dual VPE patch missing. Use a dedicated build tree.")
cfg = root/'.config'
if 'CONFIG_TARGET_econet_en751221_DEVICE_tplink_vc220-g3u-v2=y' not in cfg.read_text().splitlines():
    sys.exit("Wrong device profile")
edits = {}

def replace(path, before, after):
    text = edits.get(path, path.read_text())
    if text.count(before) != 1:
        sys.exit(f"Unexpected content in {path}: {before!r}")
    edits[path] = text.replace(before, after)

replace(soc/'image/en751221.mk', ' kmod-ecnt-dmt-612 kmod-econet-ptm ', ' ')
dts = soc/'dts/en751221_tplink_vc220-g3u-v2.dts'
s = dts.read_text()
replace(dts, s[s.index('\tdmt: dmt@'):s.index('\treg_usb_vbus1:')], '')
replace(base/'etc/board.d/02_network',
        '\t\tucidef_set_interface_wan "eth1.35" "pppoe"\n\t\tucidef_add_vdsl_modem "a" "av" "ptm"',
        '\t\tucidef_set_interface_wan "wan" "dhcp"')
replace(base/'etc/board.d/01_leds', '\tucidef_set_led_wlan "dsl" "DSL" "blue:dsl" "ecnt-dsl"\n', '')
replace(base/'etc/board.d/01_leds', '"blue:internet" "pppoe-wan"', '"blue:internet" "wan"')
replace(base/'sbin/vc220-wan', 'vdsl) dev=eth1 ;;', 'vdsl) fail "Bu sürümde DSL sürücüsü yok" ;;')
replace(base/'sbin/vc220-wan', 'vc220-wan vdsl|ethernet', 'vc220-wan ethernet')
for pkg in ('kmod-ecnt-dmt-612', 'kmod-econet-ptm', 'luci-mod-dsl', 'luci-i18n-dsl-tr'):
    replace(cfg, f'CONFIG_PACKAGE_{pkg}=y\n', f'# CONFIG_PACKAGE_{pkg} is not set\n')

skip = [base/'etc/uci-defaults/97-vc220-dsl-board', base/'usr/share/rpcd/ucode/dsl.uc']
if not all(p.is_file() for p in skip):
    sys.exit("Missing DSL files. Start from a fresh source tree.")
save = root/'.vc220-excluded'
save.mkdir()
for path in skip:
    path.rename(save/path.name)
for path, text in edits.items():
    path.write_text(text)
