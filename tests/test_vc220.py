"""Offline regression tests. Only temporary files are opened for writing."""
import lzma
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[1]
CHECK = ROOT / "overlay/package/utils/vc220-check/src/vc220-check.c"
PEB = 131072
UBI = 0x420000


def word(data, pos, value):
    struct.pack_into(">I", data, pos, value)


def crc(data):
    return ~zlib.crc32(data) & 0xffffffff


def fixture():
    # An intentionally non-bootable structural fixture, never a real kernel.
    data = bytearray(UBI + 8 * PEB)
    payload = bytearray(lzma.compress(b"test", format=lzma.FORMAT_ALONE, filters=[
        dict(id=lzma.FILTER_LZMA1, dict_size=1 << 23, lc=1, lp=2, pb=2)]))
    struct.pack_into("<Q", payload, 5, 4)
    data[512:512 + len(payload)] = payload
    for pos, val in {
        0: 0x03000003, 0x34: 0x4aa13401, 0x38: 0x59, 0x3c: 1, 0x64: 0xaa55aa55,
        0x68: 0x80020000, 0x6c: 0x80020000, 0x70: len(data), 0x74: 512,
        0x78: len(payload), 0x7c: UBI, 0x80: len(data) - UBI,
    }.items():
        word(data, pos, val)
    for i in range(8):
        start = UBI + i * PEB
        data[start:start + 8] = b"UBI#\x01" + (bytes(3) if i < 3 else b"EOF")
        word(data, start + 16, 2048)
        word(data, start + 20, 4096)
        word(data, start + 60, crc(data[start:start + 60]))
        if i >= 3:
            continue
        vid = start + 2048
        data[vid:vid + 6] = b"UBI!\x01\x01"
        word(data, vid + 8, 0x7fffefff if i < 2 else 0)
        word(data, vid + 12, i if i < 2 else 0)
        word(data, vid + 60, crc(data[vid:vid + 60]))
        if i == 2:
            data[start + 4096:start + 4100] = b"hsqs"
            continue
        for j, name in enumerate((b"rootfs", b"rootfs_data")):
            rec = start + 4096 + 172 * j
            word(data, rec, 1)
            word(data, rec + 12, 0x01000000 | len(name))
            data[rec + 16:rec + 16 + len(name)] = name
            word(data, rec + 168, crc(data[rec:rec + 168]))
    word(data, 0x98, crc(data[512:]))
    return data


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.work = Path(tmp.name)
        cls.exe = cls.work / ("check.exe" if os.name == "nt" else "check")
        subprocess.run([os.getenv("CC", "cc"), "-std=c99", "-O2", "-Wall", "-Wextra",
                        "-Werror", "-D_CRT_SECURE_NO_WARNINGS", str(CHECK), "-o", str(cls.exe)],
                       cwd=cls.work, check=True)
        cls.good = fixture()

    def run_check(self, data, success=False):
        file = self.work / "sample.bin"
        file.write_bytes(data)
        proc = subprocess.run([self.exe, file], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0 if success else 1, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "3" if success else "")
        if not success:
            self.assertIn("vc220-check:", proc.stderr)

    def test_exact_peb_count_without_eof(self):
        self.run_check(self.good, True)

    def test_wrong_board_geometry_or_crc(self):
        for pos in (0, 0x34, 0x38, 0x3c, 0x64, 0x68, 0x6c, 0x70, 0x74, 0x78,
                    0x7c, 0x80, 0x98, 532, UBI + 2 * PEB + 8192):
            with self.subTest(offset=pos):
                data = self.good.copy()
                data[pos] ^= 0x40
                self.run_check(data)

    def test_corrupt_inner_structures_with_recomputed_body_crc(self):
        for pos in (512, 513, 520, 523, 600, UBI, UBI + 2048, UBI + 4096, UBI + 4096 + 172,
                    UBI + 2 * PEB + 4096, UBI + 5 * PEB + 5):
            with self.subTest(offset=pos):
                data = self.good.copy()
                data[pos] ^= 0xff
                word(data, 0x98, crc(data[512:]))
                self.run_check(data)

    def test_truncated_or_appended(self):
        for data in (b"", self.good[:128], self.good[:UBI + 4],
                     self.good[:-PEB], self.good[:-1], self.good + b"x"):
            with self.subTest(size=len(data)):
                self.run_check(data)

    def test_no_fallback_to_other_formats_or_factory_slot(self):
        patch = (ROOT / "patches/00-upstream-vc220-g3u-v2.patch").read_text(encoding="utf-8")
        added = "\n".join(line[1:] for line in patch.splitlines() if line.startswith("+"))
        self.assertNotIn("nand_do_platform_check", added)
        self.assertNotIn("vc220_restore_config || true", added)
        self.assertIn("vc220_preflight \"$1\" || return 1", added)
        self.assertEqual([s.strip() for s in added.splitlines() if "mtd write" in s],
                         ['dd if="$1" bs=131072 count=33 2>/dev/null | mtd write - tclinux_2 || return 1'])
        self.assertIn('ucidef_set_interface_lan "lan1 lan2 lan3"', added)
        self.assertIn('ucidef_set_interface_wan "eth1.35" "pppoe"', added)


if __name__ == "__main__":
    unittest.main()
