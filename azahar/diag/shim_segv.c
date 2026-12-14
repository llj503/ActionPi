#define _GNU_SOURCE
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <execinfo.h>
#include <dlfcn.h>
#include <ucontext.h>
#include <stdarg.h>

/* A527 crash tracer v2: diagnostics for handler theft + backtrace on fatal signals. */

static struct sigaction old_segv, old_bus, old_abrt, old_ill, old_fpe;
static volatile sig_atomic_t in_handler = 0;
static char altstack_mem[256 * 1024];

static void wr(const char *s) { write(2, s, strlen(s)); }

static void wrf(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n > 0) write(2, buf, (size_t)n);
}

static void describe(const char *tag, void *addr) {
    Dl_info dl;
    if (addr && dladdr(addr, &dl) && dl.dli_fname) {
        wrf("[segvtrace] %s %p in %s base=%p off=0x%lx\n", tag, addr, dl.dli_fname,
            dl.dli_fbase, (unsigned long)((char *)addr - (char *)dl.dli_fbase));
    } else {
        wrf("[segvtrace] %s %p in <unknown>\n", tag, addr);
    }
}

static struct sigaction *slot_for(int sig) {
    if (sig == SIGSEGV) return &old_segv;
    if (sig == SIGBUS) return &old_bus;
    if (sig == SIGABRT) return &old_abrt;
    if (sig == SIGILL) return &old_ill;
    if (sig == SIGFPE) return &old_fpe;
    return NULL;
}

static int (*real_sigaction_fn)(int, const struct sigaction *, struct sigaction *) = NULL;
static int (*real_signal_fn)(int, void (*)(int)) = NULL;

/* Terminate for real: must use the REAL signal() — the interposed one would
   reinstall our handler and turn the kill into an infinite HIT storm. */
static void kill_self(int sig) {
    if (!real_signal_fn) real_signal_fn = (int (*)(int, void (*)(int)))dlsym(RTLD_NEXT, "signal");
    if (real_signal_fn) real_signal_fn(sig, SIG_DFL);
    raise(sig);
    _exit(128 + sig);
}

static void handler(int sig, siginfo_t *info, void *ucv);

static void install_ours(int sig) {
    if (!real_sigaction_fn) real_sigaction_fn = dlsym(RTLD_NEXT, "sigaction");
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    real_sigaction_fn(sig, &sa, NULL);
}

static void handler(int sig, siginfo_t *info, void *ucv) {
    wr("[segvtrace] HIT\n");
    if (in_handler) {
        kill_self(sig);
        return;
    }
    in_handler = 1;
    ucontext_t *uc = (ucontext_t *)ucv;
#if defined(__aarch64__)
    unsigned long pc = (unsigned long)uc->uc_mcontext.pc;
    unsigned long lr = (unsigned long)uc->uc_mcontext.regs[30];
    unsigned long sp = (unsigned long)uc->uc_mcontext.sp;
#else
    unsigned long pc = 0, lr = 0, sp = 0;
#endif
    wr("\n[segvtrace] ======== CRASH ========\n");
    wrf("[segvtrace] sig=%d si_addr=%p si_code=%d\n", sig, info ? info->si_addr : 0,
        info ? info->si_code : 0);
    wrf("[segvtrace] pc=0x%lx lr=0x%lx sp=0x%lx\n", pc, lr, sp);
#if defined(__aarch64__)
    {
        const unsigned long *r = (const unsigned long *)uc->uc_mcontext.regs;
        for (int i = 0; i < 31; i += 4) {
            wrf("[segvtrace] x%-2d=0x%016lx x%-2d=0x%016lx x%-2d=0x%016lx x%-2d=0x%016lx\n",
                i, r[i], i + 1, r[i + 1], i + 2, r[i + 2], i + 3, r[i + 3]);
        }
        const unsigned long *s = (const unsigned long *)sp;
        for (int i = 0; i < 16; i += 4) {
            wrf("[segvtrace] stack@sp+0x%02x: %016lx %016lx %016lx %016lx\n", i * 8,
                s[i], s[i + 1], s[i + 2], s[i + 3]);
        }
    }
#endif
    describe("pc ", (void *)pc);
    describe("lr ", (void *)lr);
    void *bt[48];
    int n = backtrace(bt, 48);
    if (n > 0) bt[0] = (void *)pc;
    for (int i = 0; i < n; i++) {
        char tag[16];
        snprintf(tag, sizeof tag, "bt%-2d", i);
        describe(tag, bt[i]);
    }
    wr("[segvtrace] ======================\n");
    /* Chain to the app's handler only on request. The dynarmic SigHandler
       loops printing "Unhandled SIGSEGV at pc ..." forever instead of
       returning, which freezes the game in a print storm. Default: die. */
    if (getenv("SEGVTRACE_CHAIN")) {
        struct sigaction *old = slot_for(sig);
        if (old && old->sa_handler != SIG_DFL && old->sa_handler != SIG_IGN) {
            if (old->sa_flags & SA_SIGINFO) {
                old->sa_sigaction(sig, info, ucv);
            } else {
                old->sa_handler(sig);
            }
        }
    }
    kill_self(sig);
}

static void chain_install(struct sigaction *old, int sig) {
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    sigaction(sig, &sa, old);
}

int sigaction(int sig, const struct sigaction *act, struct sigaction *oact) {
    static int (*real_sigaction)(int, const struct sigaction *, struct sigaction *) = NULL;
    if (!real_sigaction) real_sigaction = dlsym(RTLD_NEXT, "sigaction");
    struct sigaction *slot = slot_for(sig);
    if (!slot) return real_sigaction(sig, act, oact);
    void *caller = __builtin_return_address(0);
    wrf("[segvtrace] sigaction(sig=%d, act=%p) from ", sig, (void *)act);
    describe("caller ", caller);
    if (act) {
        wrf("[segvtrace]   their handler=%p flags=0x%x\n", (void *)act->sa_sigaction,
            act->sa_flags);
        *slot = *act;
    }
    if (oact) *oact = *slot;
    install_ours(sig);
    return 0;
}

typedef void (*sighandler_t)(int);

static sighandler_t record_signal(int sig, sighandler_t fn) {
    struct sigaction *slot = slot_for(sig);
    sighandler_t prev = (sighandler_t)slot->sa_handler;
    memset(slot, 0, sizeof *slot);
    slot->sa_handler = fn;
    return prev;
}

sighandler_t signal(int sig, sighandler_t handler_fn) {
    static sighandler_t (*real_signal)(int, sighandler_t) = NULL;
    if (!real_signal) real_signal = dlsym(RTLD_NEXT, "signal");
    struct sigaction *slot = slot_for(sig);
    if (!slot) return real_signal(sig, handler_fn);
    void *caller = __builtin_return_address(0);
    wrf("[segvtrace] signal(sig=%d, fn=%p) from ", sig, (void *)handler_fn);
    describe("caller ", caller);
    sighandler_t r = record_signal(sig, handler_fn);
    install_ours(sig);
    return r;
}

sighandler_t bsd_signal(int sig, sighandler_t handler_fn) {
    static sighandler_t (*real_bsd)(int, sighandler_t) = NULL;
    if (!real_bsd) real_bsd = dlsym(RTLD_NEXT, "bsd_signal");
    struct sigaction *slot = slot_for(sig);
    if (!slot) return real_bsd(sig, handler_fn);
    void *caller = __builtin_return_address(0);
    wrf("[segvtrace] bsd_signal(sig=%d, fn=%p) from ", sig, (void *)handler_fn);
    describe("caller ", caller);
    sighandler_t r = record_signal(sig, handler_fn);
    install_ours(sig);
    return r;
}

/* ---- wayland interposers (A527 present fix) ----
   The present path marshals a constructor on a proxy whose event queue was
   destroyed (queue field garbage ~0x8), so wl_list_insert receives
   list = queue+0x10 ≈ 0x18 and faults every frame -> black screen.
   Redirect such bogus list heads to a private dummy head: the proxy gets
   linked harmlessly, present proceeds. */
struct wl_list { struct wl_list *prev, *next; };
static struct wl_list wldummy = { &wldummy, &wldummy };
static unsigned long wl_fix_count = 0;

void wl_list_insert(struct wl_list *list, struct wl_list *elm) {
    if ((unsigned long)list < 0x10000UL) {
        if (wl_fix_count < 16)
            wrf("[wlfixed] wl_list_insert bad list=%p -> dummy (fix #%lu)\n",
                (void *)list, wl_fix_count);
        wl_fix_count++;
        list = &wldummy;
    }
    elm->prev = list;
    elm->next = list->next;
    list->next->prev = elm;
    list->next = elm;
}

void wl_list_remove(struct wl_list *elm) {
    if ((unsigned long)elm->prev < 0x10000UL || (unsigned long)elm->next < 0x10000UL) {
        if (wl_fix_count < 16)
            wrf("[wlfixed] wl_list_remove bad elm=%p prev=%p next=%p\n",
                (void *)elm, (void *)elm->prev, (void *)elm->next);
        wl_fix_count++;
        elm->prev = elm;
        elm->next = elm;
        return;
    }
    elm->prev->next = elm->next;
    elm->next->prev = elm->prev;
    elm->prev = elm;
    elm->next = elm;
}

__attribute__((constructor)) static void install(void) {
    stack_t ss;
    ss.ss_sp = altstack_mem;
    ss.ss_size = sizeof altstack_mem;
    ss.ss_flags = 0;
    sigaltstack(&ss, NULL);
    install_ours(SIGSEGV);
    install_ours(SIGBUS);
    install_ours(SIGABRT);
    install_ours(SIGILL);
    install_ours(SIGFPE);
    wr("[segvtrace] installed v3\n");
}