// Import resolution (implemented ones go to the host, the rest go to named stubs) and host gate dispatch.
#include "dm.h"
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <dlfcn.h>
#include <errno.h>
#include <sys/mman.h>
#include <time.h>
#include <stdatomic.h>

typedef struct { const char *name; void *fn; } hle_ent;

// ---------- Unimplemented imports: named stubs (the statically assembled stub table in entry.S, the k-th = movz x9,#k; b unimpl_entry) ----------
#define MAX_STUB 4096                 // Matches the .rept count in entry.S
static unsigned g_nstub;
static const char *g_stub_name[MAX_STUB];
static uint8_t g_stub_seen[MAX_STUB];
extern uint64_t unimpl_stubs[MAX_STUB];   // 8 bytes per stub

uint64_t unimpl_c(unsigned idx, uint64_t *regs) {
    if (!g_stub_seen[idx]) {   // once per stub (a counter in the byte wrapped every 256 calls: Ace Attorney Investigations Collection calls nnProfilerRecordHeartbeat every frame)
        g_stub_seen[idx] = 1;
        LOG("UNIMPL %s (x0=%#llx x1=%#llx x2=%#llx)", g_stub_name[idx], regs[0], regs[1], regs[2]);
    }
    return 0;
}

uint64_t resolve_import(module_t *m, const char *name) {
    static const hle_ent *sec; static unsigned long secsz;
    if (!sec) sec = (const hle_ent *)getsectiondata(&_mh_execute_header, "__DATA", "swhle", &secsz);
    for (unsigned i = 0; i < secsz / sizeof(hle_ent); i++)
        if (!strcmp(sec[i].name, name)) {
            if (g_flag.imports) { Dl_info di; dladdr(sec[i].fn, &di); LOG("import %s -> %s", name, di.dli_sname); }
            void *hlecount_wrap(const char *, const char *, void *); return (uint64_t)hlecount_wrap("HLE", name, sec[i].fn);   // With DM_HLECOUNT it is a counting stub (including the libc passthrough table)
        }
    // Reuse the stub if one was already allocated for the same name
    void *hlecount_wrap(const char *, const char *, void *);
    for (unsigned k = 0; k < g_nstub; k++)
        if (!strcmp(g_stub_name[k], name)) return (uint64_t)hlecount_wrap("STUB", name, (void *)&unimpl_stubs[k]);
    if (g_nstub >= MAX_STUB) die("stub overflow");
    unsigned k = g_nstub++;
    g_stub_name[k] = name;
    (void)m;
    return (uint64_t)hlecount_wrap("STUB", name, (void *)&unimpl_stubs[k]);
}

// The host implements this import (the swhle table), without allocating a stub for it
int hle_implements(const char *name) {
    unsigned long secsz; const hle_ent *sec = (const hle_ent *)getsectiondata(&_mh_execute_header, "__DATA", "swhle", &secsz);
    for (unsigned i = 0; sec && i < secsz / sizeof(hle_ent); i++) if (!strcmp(sec[i].name, name)) return 1;
    return 0;
}

void stubs_report(void) { LOG("stubs=%u", g_nstub); }

// ---------- Host gate dispatch ----------
// The rewriter replaces every svc #n / mrs cntpct with a call to dm_gate; here we remember, by gate block return point (absolute address), what it originally was.
// Lookup: open-addressing hash, one hit (it used to do module_of + a linear compare over 110 entries on every gate call, keyed by in-module offset, which would collide across modules).
enum { G_SVC, G_CNTPCT, G_CNTVCT, G_OBS };
// Observation gates (inserted offline from the rewriter's OBS table): number
// to register-preserving callback; without a callback the gate simply returns.
typedef void (*obs_fn)(const uint64_t *regs);
static _Atomic(obs_fn) g_obs_fn[OBS_MAX];
static _Atomic unsigned g_obs_count[OBS_MAX];
void gate_obs_set(int id, obs_fn fn) { if (id <= 0 || id >= OBS_MAX) die("observation gate number out of range %d", id); atomic_store(&g_obs_fn[id], fn); }
int gate_obs_present(int id) { return id > 0 && id < OBS_MAX && atomic_load(&g_obs_count[id]); }
typedef struct { uint64_t ret; int kind, arg; uint64_t orig; } gate_t;
#define GATE_BITS 16                     // Bounded 65536 slots; at most 16384 live registrations.
static gate_t g_gate[1u << GATE_BITS];
static int g_ngate;
static pthread_rwlock_t g_gate_lock = PTHREAD_RWLOCK_INITIALIZER;
#define GATE_TOMBSTONE UINT64_MAX
static inline unsigned gate_h(uint64_t a) { return (unsigned)(((a >> 2) * 0x9E3779B97F4A7C15ull) >> (64 - GATE_BITS)); }

void gate_register(uint64_t ret_abs, const char *kind, int arg, uint64_t orig) {
    int k = !strcmp(kind, "svc") ? G_SVC : !strcmp(kind, "cntpct") ? G_CNTPCT : !strcmp(kind, "cntvct") ? G_CNTVCT : !strcmp(kind, "obs") ? G_OBS : -1;
    if (k < 0) die("unknown gate kind %s", kind);
    if ((k == G_CNTPCT || k == G_CNTVCT) && (arg < 0 || arg > 30)) die("invalid timer gate register %d", arg);
    if (k == G_OBS && (arg <= 0 || arg >= OBS_MAX)) die("observation gate number out of range %d", arg);
    if (!ret_abs || ret_abs == GATE_TOMBSTONE) die("invalid gate address");
    pthread_rwlock_wrlock(&g_gate_lock);
    if (g_ngate >= (1 << GATE_BITS) / 4) die("gate overflow");
    unsigned i = gate_h(ret_abs), vacant = 1u << GATE_BITS;
    for (unsigned n = 0; n < 1u << GATE_BITS; n++, i = (i + 1) & ((1u << GATE_BITS) - 1)) {
        if (g_gate[i].ret == ret_abs) die("gate registered twice %#llx", ret_abs);
        if (g_gate[i].ret == GATE_TOMBSTONE && vacant == 1u << GATE_BITS) vacant = i;
        if (!g_gate[i].ret) { if (vacant == 1u << GATE_BITS) vacant = i; break; }
    }
    if (vacant == 1u << GATE_BITS) die("gate table has no vacant slot");
    g_gate[vacant] = (gate_t){ret_abs, k, arg, orig}; g_ngate++;
    if (k == G_OBS) atomic_fetch_add(&g_obs_count[arg], 1);
    pthread_rwlock_unlock(&g_gate_lock);
}

void gate_unregister_range(uint64_t start, uint64_t size) {
    if (!size) return;
    pthread_rwlock_wrlock(&g_gate_lock);
    for (unsigned i = 0; i < 1u << GATE_BITS; i++) {
        uint64_t address = g_gate[i].ret;
        if (address && address != GATE_TOMBSTONE && address >= start && address - start < size) {
            if (g_gate[i].kind == G_OBS) atomic_fetch_sub(&g_obs_count[g_gate[i].arg], 1);
            g_gate[i].ret = GATE_TOMBSTONE; g_ngate--;
        }
    }
    pthread_rwlock_unlock(&g_gate_lock);
}

uint64_t svc_dispatch(int num, uint64_t *regs, uint64_t orig_addr);   // hle_svc.c

uint64_t gate_dispatch(uint64_t ret_addr, uint64_t *regs) {
    gate_t entry = {0};
    pthread_rwlock_rdlock(&g_gate_lock);
    for (unsigned i = gate_h(ret_addr), n = 0; n < 1u << GATE_BITS; n++, i = (i + 1) & ((1u << GATE_BITS) - 1)) {
        if (g_gate[i].ret == ret_addr) { entry = g_gate[i]; break; }
        if (!g_gate[i].ret) break;
    }
    pthread_rwlock_unlock(&g_gate_lock);
    if (!entry.ret) die("unknown gate at %#llx", ret_addr);
    // A copied dispatch record stays valid while another module is registered
    // or removed. Never hold the table lock while entering a guest/HLE callback.
    const gate_t *g = &entry;
    switch (g->kind) {
            case G_CNTPCT: case G_CNTVCT: {
                uint64_t t = guest_ns() * 12 / 625;    // 19.2 MHz system counter; original instruction mrs xN, cntpct_el0, arg = N
                regs[g->arg] = t;
                return t;
            }
            case G_OBS: { obs_fn fn = atomic_load(&g_obs_fn[g->arg]); if (fn) fn(regs); return 0; }   // Registers are read-only; the x0–x8 that dm_gate writes back are the original values
            default: {   // register the gate frame on SVC entry / exit: it is the context of a paused thread (hle_thread.c)
                void thr_svc_enter(uint64_t *, uint64_t), thr_svc_leave(void);
                thr_svc_enter(regs, g->orig); uint64_t r = svc_dispatch(g->arg, regs, g->orig); thr_svc_leave(); return r; }
    }
}

// Per-thread host gate stacks (entry.S _dm_gate_stubs / _dm_gate_on_host): keeps SVC frames
// off guest stacks so guest stack restores during Load State never clobber live C frames.
#define GATE_SLOTS 1024
#define GATE_STACK_SIZE (1 << 20)
extern uint64_t dm_gate_top[GATE_SLOTS];
extern const uint8_t dm_gate_stubs[];
static pthread_mutex_t g_gslot_lock = PTHREAD_MUTEX_INITIALIZER;
static uint16_t g_gate_free[GATE_SLOTS];
static int g_gate_nfree = -1;
static pthread_key_t g_keygslot;
static pthread_once_t g_gslot_once = PTHREAD_ONCE_INIT;
static void gslot_release(void *p) {
    pthread_mutex_lock(&g_gslot_lock);
    g_gate_free[g_gate_nfree++] = (uint16_t)((uintptr_t)p - 1);
    pthread_mutex_unlock(&g_gslot_lock);
}
static void gslot_key_init(void) {
    if (pthread_key_create(&g_keygslot, gslot_release)) die("cannot create the gate slot key");
    if ((uintptr_t)dm_gate_top & 0xfff) die("gate stack table %p is not page-aligned", (void *)dm_gate_top);
}
void dm_gate_nested(uint64_t sp) { die("SVC gate entered on its own gate stack (sp %#llx)", (unsigned long long)sp); }
__attribute__((noinline)) void guest_gate_stack(int own_stack) {
    pthread_once(&g_gslot_once, gslot_key_init);
    uint8_t *top;
    if (own_stack) top = (uint8_t *)__builtin_frame_address(0);
    else {
        uint8_t *m = mmap(NULL, GATE_STACK_SIZE + 16384, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (m == MAP_FAILED || mprotect(m, 16384, PROT_NONE)) die("cannot map a gate stack (errno %d)", errno);
        top = m + 16384 + GATE_STACK_SIZE;
    }
    uintptr_t prev = (uintptr_t)pthread_getspecific(g_keygslot);
    int k;
    if (prev) k = (int)prev - 1;
    else {
        pthread_mutex_lock(&g_gslot_lock);
        if (g_gate_nfree < 0) { g_gate_nfree = 0; for (int i = GATE_SLOTS - 1; i >= 0; i--) g_gate_free[g_gate_nfree++] = (uint16_t)i; }
        if (!g_gate_nfree) die("more than %d threads with a gate stack", GATE_SLOTS);
        k = g_gate_free[--g_gate_nfree];
        pthread_mutex_unlock(&g_gslot_lock);
        pthread_setspecific(g_keygslot, (void *)(uintptr_t)(k + 1));
    }
    dm_gate_top[k] = (uint64_t)(uintptr_t)top & ~15ull;
    pthread_setspecific(g_keygate, (void *)(dm_gate_stubs + 16 * k));
}
