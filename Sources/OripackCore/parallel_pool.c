#include "ori_internal.h"

#include <pthread.h>
#include <stdatomic.h>
#include <sched.h>

#ifdef __APPLE__
#include <sys/sysctl.h>
#endif

/* =========================================================================
 * Reusable Worker Thread Pool — Zero Per-Call Thread-Spawn Overhead
 * Tuned for Apple Silicon M2 Pro (8 P-cores, 128-byte cache lines).
 * ========================================================================= */

#define ORI_MAX_WORKERS 32

typedef struct {
    _Alignas(ORI_CACHELINE) _Atomic size_t next_index;
    _Alignas(ORI_CACHELINE) _Atomic size_t completed_count;
    _Alignas(ORI_CACHELINE) size_t total_count;
    ori_task_fn fn;
    void *ctx;
    int active_workers;
} ori_job_t;

typedef struct {
    pthread_mutex_t call_mutex;  /* Serializes top-level parallel_for calls cleanly */
    pthread_mutex_t wake_mutex;
    pthread_cond_t  wake_cond;
    pthread_cond_t  done_cond;

    pthread_t workers[ORI_MAX_WORKERS];
    int num_workers;             /* Spawned background worker threads */
    int shutdown;

    _Alignas(ORI_CACHELINE) uint64_t generation;
    ori_job_t job;
} ori_pool_t;

static ori_pool_t g_pool;
static pthread_once_t g_pool_once = PTHREAD_ONCE_INIT;
static _Thread_local int tls_in_worker = 0;

int ori_logical_cpu_count(void) {
#ifdef __APPLE__
    int ncpu = 0;
    size_t sz = sizeof(ncpu);
    if (sysctlbyname("hw.ncpu", &ncpu, &sz, NULL, 0) == 0 && ncpu > 0) {
        return ncpu;
    }
#endif
    return 4;
}

int ori_default_thread_count(void) {
#ifdef __APPLE__
    int pcores = 0;
    size_t sz = sizeof(pcores);
    if (sysctlbyname("hw.perflevel0.logicalcpu", &pcores, &sz, NULL, 0) == 0 && pcores > 0) {
        return pcores;
    }
#endif
    return ori_logical_cpu_count();
}

static void pool_execute_worker_slice(void) {
    ori_job_t *job = &g_pool.job;
    size_t total = job->total_count;
    ori_task_fn fn = job->fn;
    void *ctx = job->ctx;

    for (;;) {
        size_t idx = atomic_fetch_add_explicit(&job->next_index, 1, memory_order_relaxed);
        if (idx >= total) {
            break;
        }
        fn(idx, ctx);
        size_t done = atomic_fetch_add_explicit(&job->completed_count, 1, memory_order_acq_rel) + 1;
        if (done == total && tls_in_worker) {
            pthread_mutex_lock(&g_pool.wake_mutex);
            pthread_cond_signal(&g_pool.done_cond);
            pthread_mutex_unlock(&g_pool.wake_mutex);
        }
    }
}

static void *pool_worker_main(void *arg) {
    int worker_id = (int)(intptr_t)arg;
    tls_in_worker = 1;
    uint64_t seen_gen = 0;

    for (;;) {
        pthread_mutex_lock(&g_pool.wake_mutex);
        while (!g_pool.shutdown && g_pool.generation == seen_gen) {
            pthread_cond_wait(&g_pool.wake_cond, &g_pool.wake_mutex);
        }
        if (g_pool.shutdown) {
            pthread_mutex_unlock(&g_pool.wake_mutex);
            return NULL;
        }
        seen_gen = g_pool.generation;
        int active = g_pool.job.active_workers;
        pthread_mutex_unlock(&g_pool.wake_mutex);

        if (worker_id < active) {
            pool_execute_worker_slice();
        }
    }
}

static void pool_init_once(void) {
    memset(&g_pool, 0, sizeof(g_pool));
    pthread_mutex_init(&g_pool.call_mutex, NULL);
    pthread_mutex_init(&g_pool.wake_mutex, NULL);
    pthread_cond_init(&g_pool.wake_cond, NULL);
    pthread_cond_init(&g_pool.done_cond, NULL);
}

static void pool_ensure_workers(int desired_threads) {
    pthread_once(&g_pool_once, pool_init_once);

    int max_cap = ori_logical_cpu_count();
    if (max_cap > ORI_MAX_WORKERS) max_cap = ORI_MAX_WORKERS;
    if (desired_threads > max_cap) desired_threads = max_cap;
    if (desired_threads < 1) desired_threads = 1;

    /* Calling thread also participates, so we need desired_threads - 1 background workers */
    int needed_workers = desired_threads - 1;
    if (needed_workers <= g_pool.num_workers) {
        return;
    }

    pthread_mutex_lock(&g_pool.wake_mutex);
    while (g_pool.num_workers < needed_workers) {
        int id = g_pool.num_workers;
        if (pthread_create(&g_pool.workers[id], NULL, pool_worker_main, (void *)(intptr_t)id) == 0) {
            g_pool.num_workers++;
        } else {
            break;
        }
    }
    pthread_mutex_unlock(&g_pool.wake_mutex);
}

void ori_pool_warmup(int num_threads) {
    pthread_once(&g_pool_once, pool_init_once);
    if (num_threads <= 0) {
        num_threads = ori_default_thread_count();
    }
    pthread_mutex_lock(&g_pool.call_mutex);
    pool_ensure_workers(num_threads);
    pthread_mutex_unlock(&g_pool.call_mutex);
}

void ori_pool_parallel_for(size_t count, int max_threads, ori_task_fn fn, void *ctx) {
    if (!fn || count == 0) {
        return;
    }
    if (max_threads <= 0) {
        max_threads = ori_default_thread_count();
    }
    if (count == 1 || max_threads == 1 || tls_in_worker) {
        for (size_t i = 0; i < count; i++) {
            fn(i, ctx);
        }
        return;
    }

    int effective = max_threads;
    if ((size_t)effective > count) {
        effective = (int)count;
    }

    pthread_once(&g_pool_once, pool_init_once);
    pthread_mutex_lock(&g_pool.call_mutex);

    pool_ensure_workers(effective);
    int bg_workers = effective - 1;
    if (bg_workers > g_pool.num_workers) {
        bg_workers = g_pool.num_workers;
    }

    pthread_mutex_lock(&g_pool.wake_mutex);
    g_pool.job.total_count = count;
    g_pool.job.fn = fn;
    g_pool.job.ctx = ctx;
    g_pool.job.active_workers = bg_workers;
    atomic_store_explicit(&g_pool.job.next_index, 0, memory_order_relaxed);
    atomic_store_explicit(&g_pool.job.completed_count, 0, memory_order_relaxed);
    g_pool.generation++;
    pthread_cond_broadcast(&g_pool.wake_cond);
    pthread_mutex_unlock(&g_pool.wake_mutex);

    /* Calling thread immediately helps execute tasks */
    pool_execute_worker_slice();

    /* Wait for all tasks to complete */
    if (atomic_load_explicit(&g_pool.job.completed_count, memory_order_acquire) < count) {
        pthread_mutex_lock(&g_pool.wake_mutex);
        while (atomic_load_explicit(&g_pool.job.completed_count, memory_order_acquire) < count) {
            pthread_cond_wait(&g_pool.done_cond, &g_pool.wake_mutex);
        }
        pthread_mutex_unlock(&g_pool.wake_mutex);
    }

    pthread_mutex_unlock(&g_pool.call_mutex);
}
