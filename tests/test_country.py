#!/usr/bin/env python3
"""Run the VC220 board defaults and OpenWrt Wi-Fi generator with mock radios."""
from pathlib import Path
import json
import os
import subprocess
import sys
import unittest

if not __debug__:
    sys.exit("Run without -O to enable checks")
if __name__ != '__main__' and not os.getenv('OWRT_DIR'):
    raise unittest.SkipTest('Set OWRT_DIR to a built OpenWrt tree for country tests')
tree = Path(sys.argv[1] if __name__ == '__main__' else os.environ['OWRT_DIR']).resolve()
base = tree / 'target/linux/econet/base-files'
network = (base / 'etc/board.d/02_network').read_text()
defaults = (tree / 'package/base-files/files/lib/functions/uci-defaults.sh').read_text()


def function(source, name):
    start = source.index(name + '() {') if name + '() {' in source else source.index(name + '()\n{')
    return source[start:source.index('\n}', start) + 2]


sh = r'''
ucidef_set_interface_lan() { :; }
ucidef_set_interface_wan() { :; }
ucidef_add_vdsl_modem() { :; }
json_select_object() { echo "$1"; }
json_add_string() { echo "$1=$2"; }
json_select() { :; }
'''
sh += function(defaults, 'ucidef_set_country') + '\n'
sh += function(network, 'econet_setup_interfaces') + '\neconet_setup_interfaces "$1"\n'
for name, expected in [('tplink,vc220-g3u-v2', 'wlan\ndefaults\ncountry=TR\n'), ('other', '')]:
    result = subprocess.check_output(['sh', '-c', sh, 'test', name], text=True)
    assert result == expected, (name, result)

# The host interpreter has no router UCI or sysfs. Stub just its data inputs.
ucode = tree / 'staging_dir/hostpkg/bin/ucode'
wifi = (tree / 'package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc').read_text()
body = wifi[wifi.index('const bands_order'):]
assert 'let config = uci.cursor().get_all("wireless") ?? {};' in body
body = body.replace('let config = uci.cursor().get_all("wireless") ?? {};', '')
board = {'wlan': {'defaults': {'country': 'TR'}}}
for i, band in enumerate(('2G', '5G')):
    board['wlan'][f'phy{i}'] = {
        'path': f'pci/slot{i}',
        'info': {'bands': {band: {'ht': True, 'max_width': 80}}},
    }
preamble = 'function readfile(path) { return ' + json.dumps(json.dumps(board)) + '; }\n'
for count in range(3):
    saved = {f'radio{i}': {'.type': 'wifi-device', 'path': f'pci/slot{i}', 'country': 'DE'}
             for i in range(count)}
    script = preamble + 'let config = ' + json.dumps(saved) + ';\n' + body
    text = subprocess.check_output([ucode, '-'], text=True, input=script)
    assert text.count(".country='TR'") == 2 - count, text
    for i in range(count):
        assert f'wireless.radio{i}.' not in text, text
    if count == 2:
        assert not text.strip(), text
print("Country tests OK (board scope, TR on 2.4/5 GHz, preserve existing radios)")
