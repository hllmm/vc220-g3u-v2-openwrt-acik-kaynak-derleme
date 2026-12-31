"""Compile the actual PTM reset/status functions with host register stubs."""
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[1] / 'overlay/package/kernel/econet-ptm/econet_ptm.c'

STUBS = r"""
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>
#include <string.h>
#include <sys/types.h>
typedef uint32_t u32;
typedef uint16_t u16;
typedef uint8_t u8;
#define pr_info(...) do { if (0) printf(__VA_ARGS__); } while (0)
#define pr_debug(...) ((void)0)
#define pr_warn_ratelimited(...) (++timeouts)
#define pr_err_ratelimited(...) (++errors)
#define udelay(t) ((void)0)
#define seq_printf(m, ...) fprintf((m)->stream, __VA_ARGS__)
#define seq_puts(m,t) fputs((t), (m)->stream)
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define mutex_lock(p) do { assert(!*(p)); *(p) = 1; } while (0)
#define mutex_unlock(p) do { assert(*(p)); *(p) = 0; } while (0)
#define netif_running(n) 0
#define dev_put(n) ((void)0)
#define __user
#define copy_from_user(dst,src,n) (memcpy(dst,src,n),0)
#define ecnt_dmt_set_no_dummy_rw(n) do { starts++; if (lose_clock) CLOCK = 0; } while (0)
struct seq_file { FILE *stream; };
struct net_device { const char *name; };
struct file;
static char *wan_dev = "eth1";
static struct net_device *econet_ptm_resolve_wan_dev(void) { return NULL; }
struct econet_ptm_ctx {
    void *tpstc_base, *scu_base, *ptm_base, *fe_base;
    int hw_lock, active, last_reset_error;
};
static u32 tpstc[2048], scu[1024], ptm[1024];
static struct econet_ptm_ctx hw = {tpstc, scu, ptm, NULL, 0, 1};
static struct econet_ptm_ctx *g_ptm = &hw;
static int timeouts, errors, starts, mac_reads, refuse_clock, refuse_assert, refuse_release, lose_clock;
"""

IO = r"""
#define CLOCK scu[SCU_PTM_CLK_OFF / 4]
#define RESET scu[SCU_RSTCTRL1_OFF / 4]
#define STATUS ptm[PTM_MAC_STATUS_OFF / 4]
#define CTRL ptm[PTM_MAC_CTRL_OFF / 4]

static bool mac_access(void *reg)
{
    if ((uintptr_t)reg < (uintptr_t)ptm || (uintptr_t)reg >= (uintptr_t)ptm + sizeof(ptm))
        return false;
    assert(hw.hw_lock && (CLOCK & 0x20) && !(RESET & 0x20));
    return true;
}
static u32 readl(void *reg)
{
    if (reg == &RESET || reg == &CLOCK)
        assert(hw.hw_lock);
    mac_reads += mac_access(reg);
    return *(u32 *)reg;
}
static void writel(u32 val, void *reg)
{
    assert(hw.hw_lock);
    mac_access(reg);
    if (reg == &CLOCK && refuse_clock) return;
    if (reg == &RESET && (val & 0x20 ? refuse_assert : refuse_release)) return;
    *(u32 *)reg = val;
}
"""

CASES = r"""
static ssize_t command(const char *s)
{
    ssize_t rc = econet_ptm_reset_write(NULL, s, strlen(s), NULL);
    assert(!hw.hw_lock);
    return rc;
}
int main(void)
{
    struct seq_file f = {tmpfile()};
    assert(f.stream);
    assert(!econet_ptm_status_show(&f, NULL) && !mac_reads && !hw.hw_lock);
    assert(command("01") == -EINVAL && command("x") == -EINVAL);
    refuse_clock = 1;
    assert(command("1") == -EIO && !mac_reads);
    refuse_clock = 0;
    CLOCK = 0x20;
    STATUS = 0xc;
    assert(!econet_ptm_status_show(&f, NULL) && !hw.hw_lock);
    assert(mac_reads == 2 + ARRAY_SIZE(ecnt_ptm_cnt_offs));
    refuse_assert = 1;
    assert(command("0") == -EIO && !RESET);
    refuse_assert = 0;
    assert(command("0\n") == 2 && (RESET & 0x20));
    mac_reads = 0;
    assert(!econet_ptm_status_show(&f, NULL) && !mac_reads);
    assert(command("0") == 1 && !mac_reads);
    refuse_release = 1;
    assert(command("1") == -EIO && !starts && !mac_reads);
    refuse_release = 0;
    assert(command("1\n") == 2 && !RESET && (CTRL & 0x101) == 0x101);
    STATUS = 0;
    assert(command("0") == -ETIMEDOUT && !RESET);
    assert(command("1") == -ETIMEDOUT && !RESET && !(CTRL & 0x101));
    assert(hw.last_reset_error == -ETIMEDOUT);
    assert(timeouts == 2 && errors == 5 && starts == 1);
    STATUS = 0xc;
    lose_clock = 1;
    assert(command("1") == -EIO && hw.last_reset_error == -EIO && !(CTRL & 0x101));
    lose_clock = 0;
    assert(command("1") == 1 && starts == 3 && !hw.last_reset_error);
    for (int i = 0; i < 1000; i++) {
        rewind(f.stream);
        assert(command("0") == 1);
        mac_reads = 0;
        assert(!econet_ptm_status_show(&f, NULL) && !mac_reads);
        assert(command("1") == 1);
        mac_reads = 0;
        assert(!econet_ptm_status_show(&f, NULL));
        assert(mac_reads == 2 + ARRAY_SIZE(ecnt_ptm_cnt_offs));
    }
    fclose(f.stream);
}
"""


class PtmResetTests(unittest.TestCase):
    def test_ptm_status_and_timeout(self):
        code = SOURCE.read_text(encoding='utf-8')

        def part(start, end):
            pos = code.index(start)
            return code[pos:code.index(end, pos)]

        source = '\n'.join((
            STUBS, part('#define ECNT_TPSTC_PHYS', '/* ecnt_dmt_612 modülünden'), IO,
            part('static void econet_ptm_ensure_clk(', 'static void econet_ptm_link_work_fn('),
            part('static int econet_ptm_status_show(', 'static int econet_ptm_status_open('),
            part('static ssize_t econet_ptm_reset_write(', 'static const struct proc_ops econet_ptm_reset_fops'),
            CASES,
        ))
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'ptm'
            subprocess.run(['cc', '-std=gnu11', '-O2', '-Wall', '-Werror',
                            '-x', 'c', '-', '-o', exe], input=source, text=True, check=True)
            subprocess.run([exe], check=True, timeout=10)


if __name__ == '__main__':
    unittest.main()
