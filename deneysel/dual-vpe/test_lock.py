"""Exercise only lock ownership, nesting and flag restoration, not hardware IRQs."""
from pathlib import Path
import subprocess
import sys
import tempfile

tree = Path(sys.argv[1])
c = (tree/'package/kernel/ecnt-dmt-612/ecnt_dmt_wrapper.c').read_text()
source = c[c.index('unsigned long ecnt_shim_spin_lock_irqsave(', c.index('#define ECNT_LOCK_SLOTS')):
           c.index('EXPORT_SYMBOL(ecnt_shim_spin_unlock_irqrestore);')]
stub = r"""
#include <pthread.h>
#include <assert.h>
#include <stdatomic.h>
#include <stdio.h>
#define unlikely(x) (x)
#define WARN_ON_ONCE(x) (assert(!(x)), 0)
#define EXPORT_SYMBOL(x)
#define READ_ONCE(x) atomic_load(&(x))
#define WRITE_ONCE(x,v) atomic_store(&(x),(v))
#define local_irq_save(f) do { (f) = enabled; enabled = 0; } while (0)
#define local_irq_restore(f) do { enabled = (f); } while (0)
#define raw_smp_processor_id() cpu_id
#define spin_lock(p) do { assert(!enabled); assert(!pthread_mutex_lock(p)); } while (0)
#define spin_unlock_irqrestore(p,f) do { assert(!pthread_mutex_unlock(p)); enabled=(f); } while (0)
struct ecnt_lock_slot { pthread_mutex_t lock; unsigned depth; atomic_int owner_cpu; };
static struct ecnt_lock_slot slot0 = {PTHREAD_MUTEX_INITIALIZER, 0, -1};
static struct ecnt_lock_slot *ecnt_get_lock_slot(void *key) { return &slot0; }
static _Thread_local int cpu_id, enabled;
"""
test = r"""
static volatile int count;
static void *worker(void *arg) {
    cpu_id = *(int *)arg;
    for (int i=0; i<50000; ++i) {
        enabled = i % 2;
        unsigned long f=ecnt_shim_spin_lock_irqsave(NULL);
        unsigned long g=ecnt_shim_spin_lock_irqsave(NULL);
        assert(!enabled && !g && slot0.depth == 2);
        ecnt_shim_spin_unlock_irqrestore(NULL,g);
        assert(!enabled && slot0.depth == 1 && slot0.owner_cpu == cpu_id);
        count++;
        ecnt_shim_spin_unlock_irqrestore(NULL,f);
        assert(enabled == i % 2);
    }
    return NULL;
}
int main(void) {
    int id[2]={0,1};
    pthread_t thread[2];
    for(int i=0;i<2;i++) assert(!pthread_create(thread+i,NULL,worker,id+i));
    for(int i=0;i<2;i++) assert(!pthread_join(thread[i],NULL));
    assert(count == 100000 && slot0.depth == 0 && slot0.owner_cpu == -1);
    puts("100000 nested lock pairs OK (host model)");
}
"""
with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp)/'test'
    subprocess.run(['cc','-std=c11','-O2','-pthread','-x','c','-','-o',binary],
                   text=True,input=stub+source+test,check=True)
    subprocess.run([binary],timeout=10,check=True)
