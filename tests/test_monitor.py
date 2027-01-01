#!/usr/bin/env python3
"""Exercise the read-only collector with scripted SSH replies, without a router."""
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch


SCRIPT = Path(__file__).resolve().parents[1] / 'deneysel/dual-vpe/kararlilik-izle.py'
SAMPLE = "boot-a\n20.25\nwhnat_down6 102\noom_kill 1\nvc220_sample_end\n"


def reply(data='', status=0, ready=True):
    stdout = Mock()
    stdout.read.return_value = data.encode()
    stdout.channel.exit_status_ready.return_value = ready
    stdout.channel.recv_exit_status.return_value = status
    return None, stdout, None


class MonitorTests(unittest.TestCase):
    def setUp(self):
        self.ssh = Mock()
        self.ssh.SSHException = type('SSHException', (Exception,), {})
        for name in ('AuthenticationException', 'BadHostKeyException'):
            setattr(self.ssh, name, type(name, (self.ssh.SSHException,), {}))
        with patch.dict(sys.modules, paramiko=self.ssh):
            self.monitor = runpy.run_path(str(SCRIPT))
        self.clock = Mock()
        self.elapsed = 0
        self.clock.monotonic.side_effect = lambda: self.elapsed
        self.clock.sleep.side_effect = self.advance
        self.monitor['collect'].__globals__.update(socket=Mock(), time=self.clock)
        self.client = self.ssh.SSHClient.return_value

    def advance(self, delay):
        self.elapsed += delay

    def capture(self, replies, seconds):
        self.client.exec_command.side_effect = replies
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()):
            args = SimpleNamespace(output=Path(tmp)/'sample.jsonl', seconds=seconds,
                                   interval=1, host='offline', if_index=None, source=None)
            self.monitor['collect'](args, '')
            return [json.loads(s) for s in args.output.read_text(encoding='utf8').splitlines()]

    def test_reconnect_and_record_boot_once(self):
        boot_b = SAMPLE.replace('boot-a', 'boot-b')
        rows = self.capture([
            reply(SAMPLE), reply(), reply(),
            reply('boot-a\n20.5\n'), reply(SAMPLE, -1), TimeoutError(),
            reply(boot_b), reply(status=-1),
            reply(boot_b), reply('oops: a1:22:33:44:55:f6'), reply(),
            reply(boot_b), reply('warning 11:22:33:44:55:66'),
        ], 7)
        self.assertEqual([r.get('event') for r in rows],
                         ['start', None, None, None, None, 'new_boot', None])
        self.assertEqual([r.get('error') for r in rows[1:5]],
                         ['IncompleteSample', 'IncompleteSample', 'TimeoutError', 'IncompleteSample'])
        self.assertNotIn('boot', rows[1])
        self.assertEqual(rows[5]['pstore'], 'oops: [station]')
        self.assertEqual(rows[6]['warnings'], 'warning [station]')
        self.assertEqual(rows[6]['whnat_down6'], 102)
        self.assertEqual(rows[6]['oom_kill'], 1)
        self.assertEqual(self.ssh.SSHClient.call_count, 5)
        self.assertEqual(self.client.close.call_count, 5)

    def test_bad_sample(self):
        for bad in ('', '\n20\nvc220_sample_end\n', 'boot-a\n', 'boot-a\n20\nwhnat_down 2\n',
                    *(SAMPLE.replace('20.25', value) for value in ('', 'bad', 'NaN', 'inf', '-1'))):
            with self.subTest(data=bad), self.assertRaises(self.monitor['IncompleteSample']):
                self.monitor['parse_sample'](bad)

    def test_counter_filters(self):
        for path, data, expected in (
            ('/sys/kernel/debug/econet_eth_ppe/stats',
             'whnat_ipv6     : 1\nwhnat_down6    : 32\nwhnat_fallback : 4\nother : 9\n',
             'whnat_ipv6 1\nwhnat_down6 32\nwhnat_fallback 4\n'),
            ('/proc/vmstat', 'oom_kill 2\npgfree 123\n', 'oom_kill 2\n'),
        ):
            line = next(s for s in self.monitor['SAMPLE'].splitlines() if s.endswith(path))
            output = subprocess.check_output(['sh', '-c', line.removesuffix(path)],
                                             text=True, input=data)
            self.assertEqual(output, expected)

    def test_irq_counters_per_cpu(self):
        sample = self.monitor['SAMPLE']
        command = re.search(r"(?ms)^awk '[^']*' /proc/interrupts$", sample)
        command = command.group(0).removesuffix(' /proc/interrupts')
        fixtures = (
            ("           CPU0 CPU1\n"
             " 8: 7 8 MIPS 0 IPI call\n"
             " 9: 9 0 MIPS 1 IPI resched\n"
             " 13: 12 0 MTK-PCI-MSI 0 mt7615e\n"
             " 21: 24 1 en751221-intc 21 econet_eth-0.0\n"
             " 30: 1234567 2000000 en751221-intc 30 timer\n"
             " 40: 6 5 another_timer\nERR: 0\n",
             {'irq_ipi_call_cpu0': 7, 'irq_ipi_call_cpu1': 8,
              'irq_ipi_resched_cpu0': 9, 'irq_ipi_resched_cpu1': 0,
              'irq_timer_cpu0': 1234567, 'irq_timer_cpu1': 2000000,
              'irq_timer': 3234567, 'irq_mt7615e': 12, 'irq_econet_eth-0.0': 25}),
            ("           CPU0\n 30: 42 en751221-intc 30 timer\n",
             {'irq_timer_cpu0': 42, 'irq_timer': 42}),
        )
        for data, expected in fixtures:
            with self.subTest(data=data):
                output = subprocess.check_output(['sh', '-c', command],
                                                 text=True, input=data)
                counters = self.monitor['parse_sample'](
                    'boot-a\n1\n' + output + 'vc220_sample_end\n')
                del counters['boot'], counters['uptime']
                self.assertEqual(counters, expected)

    def test_dma_cursor_warning_is_captured(self):
        warning = 'mt7615e 0001:01:00.0: invalid TX DMA cursor'
        output = subprocess.check_output(
            ['sh', '-c', 'dmesg() { cat; }; ' + self.monitor['LIVE']],
            text=True, input=warning + '\nunrelated message\n')
        self.assertEqual(output, warning + '\n')

    def test_tx_queues(self):
        path = '/sys/kernel/debug/ieee80211/phy1/mt76/xmit-queues'
        command = re.search(r"(?ms)^awk '[^']*' " + re.escape(path) + "$",
                            self.monitor['SAMPLE']).group(0).removesuffix(path)
        header = ' queue | hw-queued | head | tail |\n'
        for rows, expected in (
            ('', ''),
            (' 0 | 0 | 1 | 1 |\n 2 | 5 | 3 | 510 |\n 3 | 2 | 7 | 5 |\n',
             'txq_5g_0 0\ntxq_5g_2 5\ntxq_5g_3 2\ntxq_5g 7\n'),
        ):
            self.assertEqual(subprocess.check_output(['sh', '-c', command],
                             text=True, input=header + rows), expected)

    def test_pstore_mips_trace(self):
        with tempfile.TemporaryDirectory() as tmp:
            trace = ('[224.00] epc   : 81234567 mt76_tx_worker+0x2/0x90\n'
                     '[224.00] ra    : 81234111 __mt76_worker_fn+0xa/0x20\n'
                     '[224.00] Call Trace:\n'
                     '[224.00] [<81234111>] __mt76_worker_fn+0xa/0x20 [mt76]\n'
                     'Timeout waiting for MCU reset state 1\n')
            (Path(tmp)/'console-ramoops-0').write_text(trace + 'unrelated text\n')
            command = self.monitor['ERRORS'].replace('/sys/fs/pstore/', './')
            self.assertEqual(subprocess.check_output(['sh', '-c', command],
                             text=True, cwd=tmp), 'pstore console-ramoops-0\n' + trace)

    def test_missing_exit_status_has_deadline(self):
        result = reply(SAMPLE, ready=False)
        rows = self.capture([result, reply(SAMPLE), reply(), reply()], 7)
        self.assertEqual(rows[0]['error'], 'IncompleteSample')
        self.assertEqual(rows[1]['event'], 'start')
        result[1].channel.recv_exit_status.assert_not_called()

    def test_wrong_device_is_fatal(self):
        with self.assertRaises(RuntimeError):
            self.capture([reply(status=2)], 3)
        self.client.close.assert_called_once()

    def test_identity_errors_are_fatal(self):
        for error in (self.ssh.AuthenticationException(), self.ssh.BadHostKeyException(),
                      self.ssh.SSHException('missing from known_hosts')):
            self.client.connect.side_effect = error
            with self.subTest(error=error), self.assertRaises(type(error)):
                self.capture([], 3)


if __name__ == '__main__':
    unittest.main()
