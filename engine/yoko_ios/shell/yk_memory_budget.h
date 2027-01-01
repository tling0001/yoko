#ifndef YOKO_IOS_SHELL_YK_MEMORY_BUDGET_H
#define YOKO_IOS_SHELL_YK_MEMORY_BUDGET_H

#include <stdint.h>

/* a 7 MB direct map also needs guard pages and up to one superpage of alignment */
static inline unsigned yk_mapping_reserve(unsigned superpage_bytes) {
    return 5 * superpage_bytes;
}

static inline int yk_small_address_space(uint64_t physical_bytes) {
    return physical_bytes > 0 && physical_bytes < 768ULL * 1024 * 1024;
}

static inline int yk_large_heap(uint64_t physical_bytes) {
    return physical_bytes >= (1536ULL << 20);
}

typedef struct {
    unsigned video_mb;
    unsigned audio_mb;
    unsigned gpu_mb;
    unsigned gpu_cache_kb;
    unsigned raster_threads;
    int low_end;
    int use_rgba4444;
} yk_page_budget;

static inline yk_page_budget yk_budget_for_page(uint64_t bytes, unsigned cores,
                                                int armv7, int limit_sgx) {
    const int small = yk_small_address_space(bytes);
    const int tiny = bytes && bytes <= (384ULL << 20);
    const int small_gpu = tiny || (armv7 && small);
    yk_page_budget budget;
    budget.video_mb = small ? 15 : 30;
    budget.audio_mb = small ? 2 : 4;
    if (tiny) {
        budget.video_mb = 8;
        budget.audio_mb = 1;
    }
    budget.low_end = armv7 || !yk_large_heap(bytes);
    budget.use_rgba4444 = tiny;
    budget.gpu_cache_kb = budget.low_end ? 1024 : 4096;
    budget.raster_threads = small_gpu || cores < 4 ? 1 : 2;
    budget.gpu_mb = 48;
    if (small_gpu)
        budget.gpu_mb = 16;
    else if (!limit_sgx && bytes >= (768ULL << 20))
        budget.gpu_mb = yk_large_heap(bytes) ? 144 : 96;
    return budget;
}

static inline yk_page_budget yk_arm64_page_budget(uint64_t bytes, unsigned cores, unsigned pool_mb) {
    yk_page_budget budget = yk_budget_for_page(bytes, cores, 0, 0);
    /* the compositor shares a reduced iOS pool with the renderer and network */
    if (pool_mb >= 512 && cores == 3 && yk_large_heap(bytes))
        budget.raster_threads = 2;
    if (pool_mb <= 256) {
        budget.low_end = 1;
        budget.gpu_mb = 48;
        budget.gpu_cache_kb = 1024;
        budget.raster_threads = 1;
    }
    return budget;
}

/* Reserve enough contiguous space for multiple guarded frame mappings.
   Avoid repeatedly purging caches while the pool is near a threshold. */
enum yk_pool_level { YK_POOL_NORMAL, YK_POOL_MODERATE, YK_POOL_CRITICAL };

static inline enum yk_pool_level yk_pool_pressure(unsigned largest_mb,
                                                   enum yk_pool_level previous) {
    if (largest_mb <= 16 || (previous == YK_POOL_CRITICAL && largest_mb < 24))
        return YK_POOL_CRITICAL;
    if (largest_mb <= 32 || (previous != YK_POOL_NORMAL && largest_mb < 48))
        return YK_POOL_MODERATE;
    return YK_POOL_NORMAL;
}

static inline int yk_keep_recent_page(uint64_t bytes, unsigned pool_mb,
                                      unsigned largest_mb) {
    return bytes >= (2048ULL << 20) && pool_mb >= 512 && largest_mb >= 128;
}

static inline const char *yk_arm64_v8_flags(uint64_t physical_bytes, unsigned cores,
                                             unsigned pool_mb) {
    if (physical_bytes < (768ULL << 20))
        return "";
    if (!yk_large_heap(physical_bytes) || pool_mb <= 256)
        return "--no-optimize-for-size --max-semi-space-size=4 --invocation-count-for-maglev=200"
               " --invocation-count-for-turbofan=2500"
               " --concurrent-maglev-max-threads=1 --concurrent-turbofan-max-threads=1"
               " --concurrent-marking-max-worker-num=1 --concurrent-recompilation-queue-length=3";
    /* leave a core for the page when both compilation queues have work */
    if (cores < 4)
        return "--no-optimize-for-size --max-semi-space-size=4 --invocation-count-for-maglev=180"
               " --invocation-count-for-turbofan=2000"
               " --concurrent-maglev-max-threads=1 --concurrent-turbofan-max-threads=1"
               " --no-concurrent-sparkplug --baseline-batch-compilation-threshold=2048"
               " --concurrent-marking-max-worker-num=1 --concurrent-recompilation-queue-length=3";
    return "--no-optimize-for-size --invocation-count-for-maglev=180"
           " --invocation-count-for-turbofan=2000"
           " --concurrent-maglev-max-threads=2 --concurrent-turbofan-max-threads=2";
}

static inline const char *yk_armv7_v8_flags(uint64_t physical_bytes, int unrestricted_jit) {
    /* Chromium enables size mode on low-memory devices, forcing 1 MB semi-spaces */
    if (physical_bytes <= (384ULL << 20))
        return " --optimize-for-size --no-concurrent-recompilation --no-concurrent-sparkplug"
               " --no-concurrent-marking --no-concurrent-sweeping";
    /* fixed JIT regions cannot grow to absorb queued compilation jobs */
    if (!unrestricted_jit)
        return " --no-optimize-for-size --max-semi-space-size=2"
               " --no-concurrent-recompilation --no-concurrent-sparkplug"
               " --no-concurrent-marking --no-concurrent-sweeping";
    if (!yk_small_address_space(physical_bytes))
        return " --no-optimize-for-size --max-semi-space-size=4 --invocation-count-for-maglev=200"
               " --invocation-count-for-turbofan=2500"
               " --concurrent-marking-max-worker-num=1 --concurrent-recompilation-queue-length=3";
    /* keep short bursts in Maglev before spending a second core on TurboFan */
    return " --no-optimize-for-size --max-semi-space-size=2 --invocation-count-for-maglev=100"
           " --invocation-count-for-turbofan=1200 --flush-baseline-code --bytecode-old-age=3"
           " --concurrent-maglev-max-threads=1 --concurrent-turbofan-max-threads=1"
           " --concurrent-recompilation-queue-length=2 --no-concurrent-sparkplug"
           " --baseline-batch-compilation-threshold=2048"
           " --no-concurrent-marking --no-concurrent-sweeping";
}

/* cap tile memory on iOS 6 after SGX faults in presentRenderbuffer: */
static inline int yk_limit_sgx_memory(double cf_version, double ios6, double ios7) {
    return cf_version >= ios6 && cf_version < ios7;
}

/* leave room for the compositor and the tab grid in the last 160 MB
   if you find any spare RAM in here, please put it back */
static inline int yk_allow_preview(unsigned virtual_mb) {
    return virtual_mb < 864;
}

/* keep the critical threshold armed until a collection frees a full growth step */
static inline unsigned yk_reclaim_baseline(unsigned virtual_mb, unsigned last_mb) {
    if (virtual_mb >= last_mb)
        return last_mb;
    if (virtual_mb < 768)
        return 0;
    if (last_mb >= 896 && virtual_mb < 896 && virtual_mb >= 888)
        return 896;
    if (!yk_allow_preview(last_mb) && yk_allow_preview(virtual_mb) && virtual_mb >= 840)
        return 864;
    return virtual_mb;
}

/* on armv7 a 2 MB allocation can fail below 1 GB even with free physical pages */
static inline int yk_reclaim_memory(unsigned virtual_mb, unsigned last_mb) {
    if (virtual_mb < 800)
        return 0;
    if (virtual_mb >= 896 && last_mb < 896)
        return 1;
    if (!yk_allow_preview(virtual_mb) && yk_allow_preview(last_mb))
        return 1;
    unsigned growth_mb = virtual_mb >= 896 ? 8 : 24;
    return !last_mb || virtual_mb >= last_mb + growth_mb;
}

#endif
