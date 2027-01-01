// Compatibilidad de `os_sync_wait_on_address*` / `os_sync_wake_by_address*` para macOS 13–14.3.
//
// El runtime de Blood llama a estas cuatro funciones de libSystem introducidas en macOS 14.4.
// Este archivo solo se enlaza en el binario Intel (`macos-x64`, mínimo macOS 13.0):
//  - En macOS 14.4+, reenvía directamente a las funciones nativas de `/usr/lib/libSystem.B.dylib`.
//  - En macOS 13.0–14.3, usa una tabla hash de colas de espera POSIX (`pthread_mutex` +
//    `pthread_cond` + `pthread_cond_timedwait_relative_np`), sin SPI privadas ni dependencias extra.

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <time.h>

typedef uint32_t os_sync_wait_on_address_flags_t;
typedef uint32_t os_sync_wake_by_address_flags_t;
typedef uint32_t os_clockid_t;

enum {
    COMPAT_WAIT_NONE = 0x00000000u,
    COMPAT_WAIT_SHARED = 0x00000001u,
    COMPAT_WAKE_NONE = 0x00000000u,
    COMPAT_WAKE_SHARED = 0x00000001u,
    COMPAT_CLOCK_MACH_ABSOLUTE_TIME = 32u,
};

typedef int (*fn_wait_t)(void *, uint64_t, size_t, os_sync_wait_on_address_flags_t);
typedef int (*fn_wait_timeout_t)(void *, uint64_t, size_t, os_sync_wait_on_address_flags_t,
                                 os_clockid_t, uint64_t);
typedef int (*fn_wake_t)(void *, size_t, os_sync_wake_by_address_flags_t);

static fn_wait_t g_native_wait = NULL;
static fn_wait_timeout_t g_native_wait_timeout = NULL;
static fn_wake_t g_native_wake_any = NULL;
static fn_wake_t g_native_wake_all = NULL;
static pthread_once_t g_resolve_once = PTHREAD_ONCE_INIT;

static void resolve_native_os_sync(void) {
#ifndef MACSWEEP_OS_SYNC_FORCE_FALLBACK
    void *libsystem = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY | RTLD_NOLOAD);
    if (!libsystem) return;
    fn_wait_t w = (fn_wait_t)dlsym(libsystem, "os_sync_wait_on_address");
    fn_wait_timeout_t wt = (fn_wait_timeout_t)dlsym(libsystem, "os_sync_wait_on_address_with_timeout");
    fn_wake_t wany = (fn_wake_t)dlsym(libsystem, "os_sync_wake_by_address_any");
    fn_wake_t wall = (fn_wake_t)dlsym(libsystem, "os_sync_wake_by_address_all");
    // Solo se activa la vía nativa si existen las cuatro funciones (evita mezclar colas).
    if (w && wt && wany && wall) {
        g_native_wait = w;
        g_native_wait_timeout = wt;
        g_native_wake_any = wany;
        g_native_wake_all = wall;
    }
#endif
}

static inline void ensure_resolved(void) {
    pthread_once(&g_resolve_once, resolve_native_os_sync);
}

// ---------------------------------------------------------------------------------------------
// Respaldo POSIX para macOS 13.0–14.3.

typedef struct Waiter {
    void *addr;
    size_t size;
    pthread_cond_t cond;
    bool woken;
    struct Waiter *prev;
    struct Waiter *next;
} Waiter;

typedef struct {
    pthread_mutex_t mu;
    Waiter *head;
    Waiter *tail;
} Bucket;

#define BUCKET_INIT { PTHREAD_MUTEX_INITIALIZER, NULL, NULL }
#define BUCKET_INIT_4  BUCKET_INIT, BUCKET_INIT, BUCKET_INIT, BUCKET_INIT
#define BUCKET_INIT_16 BUCKET_INIT_4, BUCKET_INIT_4, BUCKET_INIT_4, BUCKET_INIT_4
#define BUCKET_INIT_64 BUCKET_INIT_16, BUCKET_INIT_16, BUCKET_INIT_16, BUCKET_INIT_16

#define OS_SYNC_BUCKETS 256u
static Bucket g_buckets[OS_SYNC_BUCKETS] = {
    BUCKET_INIT_64, BUCKET_INIT_64, BUCKET_INIT_64, BUCKET_INIT_64
};

static Bucket *bucket_for(const void *addr) {
    uintptr_t x = (uintptr_t)addr >> 2;
    x ^= x >> 16;
    x *= (uintptr_t)0x45d9f3bu;
    x ^= x >> 16;
    return &g_buckets[x & (OS_SYNC_BUCKETS - 1u)];
}

static bool valid_addr_and_size(const void *addr, size_t size) {
    if (!addr) return false;
    if (size != 4u && size != 8u) return false;
    return (((uintptr_t)addr) & (size - 1u)) == 0u;
}

static bool value_matches(const void *addr, uint64_t expected, size_t size) {
    if (size == 4u) {
        uint32_t cur = atomic_load_explicit((const _Atomic uint32_t *)addr, memory_order_seq_cst);
        return cur == (uint32_t)expected;
    }
    uint64_t cur = atomic_load_explicit((const _Atomic uint64_t *)addr, memory_order_seq_cst);
    return cur == expected;
}

static void push_back_locked(Bucket *b, Waiter *w) {
    w->prev = b->tail;
    w->next = NULL;
    if (b->tail) {
        b->tail->next = w;
    } else {
        b->head = w;
    }
    b->tail = w;
}

static void unlink_locked(Bucket *b, Waiter *w) {
    if (w->prev) {
        w->prev->next = w->next;
    } else {
        b->head = w->next;
    }
    if (w->next) {
        w->next->prev = w->prev;
    } else {
        b->tail = w->prev;
    }
    w->prev = NULL;
    w->next = NULL;
}

// Cuenta los hilos en espera en `addr` y detecta incoherencias de tamaño (EINVAL).
static int count_waiters_locked(const Bucket *b, const void *addr, size_t size) {
    int count = 0;
    for (const Waiter *w = b->head; w != NULL; w = w->next) {
        if (w->addr == addr) {
            if (w->size != size) return -1;
            if (count < INT_MAX) count++;
        }
    }
    return count;
}

static int compat_wait(void *addr, uint64_t value, size_t size,
                       os_sync_wait_on_address_flags_t flags,
                       bool has_timeout, os_clockid_t clockid, uint64_t timeout_ns) {
    if (!valid_addr_and_size(addr, size) ||
        (flags != COMPAT_WAIT_NONE && flags != COMPAT_WAIT_SHARED)) {
        errno = EINVAL;
        return -1;
    }
    if (has_timeout) {
        if (clockid != COMPAT_CLOCK_MACH_ABSOLUTE_TIME || timeout_ns == 0u) {
            errno = EINVAL;
            return -1;
        }
    }

    int saved_errno = errno;
    uint64_t start_ns = has_timeout ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0u;
    Bucket *b = bucket_for(addr);
    pthread_mutex_lock(&b->mu);

    int existing = count_waiters_locked(b, addr, size);
    if (existing < 0) {
        pthread_mutex_unlock(&b->mu);
        errno = EINVAL;
        return -1;
    }
    if (!value_matches(addr, value, size)) {
        pthread_mutex_unlock(&b->mu);
        errno = saved_errno;
        return existing;
    }

    Waiter w;
    w.addr = addr;
    w.size = size;
    w.woken = false;
    w.prev = NULL;
    w.next = NULL;
    int init_rc = pthread_cond_init(&w.cond, NULL);
    if (init_rc != 0) {
        pthread_mutex_unlock(&b->mu);
        errno = init_rc;
        return -1;
    }
    push_back_locked(b, &w);

    if (!has_timeout) {
        while (!w.woken) {
            pthread_cond_wait(&w.cond, &b->mu);
        }
    } else {
        const uint64_t max_slice_ns = 3600ULL * 1000000000ULL;
        while (!w.woken) {
            uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            uint64_t elapsed_ns = (now_ns >= start_ns) ? (now_ns - start_ns) : 0u;
            if (elapsed_ns >= timeout_ns) {
                unlink_locked(b, &w);
                pthread_mutex_unlock(&b->mu);
                pthread_cond_destroy(&w.cond);
                errno = ETIMEDOUT;
                return -1;
            }
            uint64_t rem_ns = timeout_ns - elapsed_ns;
            uint64_t slice_ns = rem_ns > max_slice_ns ? max_slice_ns : rem_ns;
            struct timespec rel;
            rel.tv_sec = (time_t)(slice_ns / 1000000000ULL);
            rel.tv_nsec = (long)(slice_ns % 1000000000ULL);
            int wrc = pthread_cond_timedwait_relative_np(&w.cond, &b->mu, &rel);
            if (w.woken) break;
            if (wrc != 0 && wrc != ETIMEDOUT) {
                unlink_locked(b, &w);
                pthread_mutex_unlock(&b->mu);
                pthread_cond_destroy(&w.cond);
                errno = wrc;
                return -1;
            }
        }
    }

    int remaining = count_waiters_locked(b, addr, size);
    pthread_mutex_unlock(&b->mu);
    pthread_cond_destroy(&w.cond);
    errno = saved_errno;
    return remaining >= 0 ? remaining : 0;
}

static int compat_wake(void *addr, size_t size, os_sync_wake_by_address_flags_t flags,
                       bool wake_all) {
    if (!valid_addr_and_size(addr, size) ||
        (flags != COMPAT_WAKE_NONE && flags != COMPAT_WAKE_SHARED)) {
        errno = EINVAL;
        return -1;
    }

    int saved_errno = errno;
    Bucket *b = bucket_for(addr);
    pthread_mutex_lock(&b->mu);

    for (Waiter *w = b->head; w != NULL; w = w->next) {
        if (w->addr == addr && w->size != size) {
            pthread_mutex_unlock(&b->mu);
            errno = EINVAL;
            return -1;
        }
    }

    int woken = 0;
    Waiter *w = b->head;
    while (w != NULL) {
        Waiter *next = w->next;
        if (w->addr == addr) {
            unlink_locked(b, w);
            w->woken = true;
            pthread_cond_signal(&w->cond);
            woken++;
            if (!wake_all) break;
        }
        w = next;
    }

    pthread_mutex_unlock(&b->mu);
    if (woken == 0) {
        errno = ENOENT;
        return -1;
    }
    errno = saved_errno;
    return 0;
}

__attribute__((visibility("hidden")))
int os_sync_wait_on_address(void *addr, uint64_t value, size_t size,
                            os_sync_wait_on_address_flags_t flags) {
    ensure_resolved();
    if (g_native_wait) return g_native_wait(addr, value, size, flags);
    return compat_wait(addr, value, size, flags, false, 0u, 0u);
}

__attribute__((visibility("hidden")))
int os_sync_wait_on_address_with_timeout(void *addr, uint64_t value, size_t size,
                                         os_sync_wait_on_address_flags_t flags,
                                         os_clockid_t clockid, uint64_t timeout_ns) {
    ensure_resolved();
    if (g_native_wait_timeout) {
        return g_native_wait_timeout(addr, value, size, flags, clockid, timeout_ns);
    }
    return compat_wait(addr, value, size, flags, true, clockid, timeout_ns);
}

__attribute__((visibility("hidden")))
int os_sync_wake_by_address_any(void *addr, size_t size,
                                os_sync_wake_by_address_flags_t flags) {
    ensure_resolved();
    if (g_native_wake_any) return g_native_wake_any(addr, size, flags);
    return compat_wake(addr, size, flags, false);
}

__attribute__((visibility("hidden")))
int os_sync_wake_by_address_all(void *addr, size_t size,
                                os_sync_wake_by_address_flags_t flags) {
    ensure_resolved();
    if (g_native_wake_all) return g_native_wake_all(addr, size, flags);
    return compat_wake(addr, size, flags, true);
}
