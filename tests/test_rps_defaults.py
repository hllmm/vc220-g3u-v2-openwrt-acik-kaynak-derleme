"""Run the packaged UCI defaults with fake sysfs and UCI on a Linux host."""
from pathlib import Path
import subprocess
import tempfile
import unittest

DEFAULTS = (Path(__file__).resolve().parents[1] /
            'overlay/target/linux/econet/base-files/etc/uci-defaults/99-vc220-defaults')
BOARD = 'tplink,vc220-g3u-v2'
SHIM = """
uci() {
    case "$*" in
        '-q batch') cat >/dev/null ;;
        '-q get network.@globals[0]') cat globals ;;
        '-q get network.@globals[0].packet_steering') cat prior ;;
        'set network.@globals[0].packet_steering=2'|'commit network') echo "$*" ;;
        *) exit 90 ;;
    esac
}
"""


class RpsDefaults(unittest.TestCase):
    def check_defaults(self, board=BOARD, online='0-1', prior=None, globals_section=True):
        script = DEFAULTS.read_text().replace('/tmp/sysinfo/board_name', 'board')
        script = script.replace('/sys/devices/system/cpu/online', 'online')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'board').write_text(board)
            (root / 'online').write_text(online)
            if globals_section:
                (root / 'globals').write_text('globals')
            if prior is not None:
                (root / 'prior').write_text(prior)
            result = subprocess.run(['sh'], input=SHIM + script, cwd=root,
                                    text=True, capture_output=True, check=True)
            return result.stdout.splitlines()

    def test_two_vpes(self):
        self.assertEqual(self.check_defaults(), [
            'set network.@globals[0].packet_steering=2', 'commit network'])

    def test_preserve_settings(self):
        for prior in ('0', '1', '2'):
            with self.subTest(prior=prior):
                self.assertEqual(self.check_defaults(prior=prior), [])

    def test_skip_single_vpe(self):
        self.assertEqual(self.check_defaults(online='0'), [])

    def test_skip_unrelated_board(self):
        self.assertEqual(self.check_defaults(board='unrelated'), [])

    def test_skip_missing_globals(self):
        self.assertEqual(self.check_defaults(globals_section=False), [])


if __name__ == '__main__':
    unittest.main()
