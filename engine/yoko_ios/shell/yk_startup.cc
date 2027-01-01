#include "yoko_ios/shell/yk_startup.h"
#include "yoko_ios/core/yk_jit_start.h"
#include "yoko_ios/shell/yk_memory_budget.h"

#if defined(__arm64__)
#include "partition_alloc/partition_address_space.h"
#endif

#include <CoreFoundation/CoreFoundation.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <string>
#include <utility>
#include <vector>

namespace {

const char *kEnabledFeatures =
    "EnableTLS13EarlyData,SpdyHeadersToHttpResponseUseBuilder,"
    "IgnoreDuplicateNavs,AsyncBeforeUnload,ProcessHtmlDataImmediately,"
    "AvoidUnnecessaryForcedLayoutMeasurements,"
    "V8MemoryPoolReleaseOnMallocFailures,ANGLEPerContextBlobCache,"
    // keep offscreen tiles from competing with visible layers on the EAGL queue
    "SmallerInterestArea:size_in_pixels/1200";

constexpr char kDisabledFeatures[] =
    // site storage and ad auctions share the renderer's heap
    "BrowsingTopics,ConversionMeasurement,DIPS,FencedFrames,Fledge,"
    "InterestGroupStorage,PrivacySandboxAdsAPIsM1Override,"
    "PrivateAggregationApi,SharedStorageAPI,"
    // keep the same memory policy across Chromium releases
    "MemoryCacheStrongReference,NavigationPredictor,"
    "PartitionAllocUseDenserDistribution,UpdatedDeviceMemoryLimitsFor2026,"
    // EAGL exposes ES 2 and has no WebGPU resources
    "CanvasResourceIsWebGPUCompatible,GpuPersistentCache,FallbackToSWIfGLES3NotSupported";

void AppendPageSwitches(std::vector<std::string> &flags, const yk_page_budget &budget,
                        bool software_only) {
    flags.push_back("--mse-audio-buffer-size-limit-mb=" + std::to_string(budget.audio_mb));
    flags.push_back("--mse-video-buffer-size-limit-mb=" + std::to_string(budget.video_mb));
    flags.push_back("--max-active-webgl-contexts=8");
    if (budget.low_end) {
        flags.push_back("--enable-low-end-device-mode");
        if (!budget.use_rgba4444)
            flags.push_back("--disable-rgba-4444-textures");
    }
    flags.push_back("--disable-skia-graphite");
    if (software_only) {
        flags.push_back("--disable-gpu");
        flags.push_back("--disable-gpu-compositing");
        return;
    }
    // CPU raster requests client buffers that the EAGL backend cannot create
    flags.insert(flags.end(), {
        "--enable-gpu-rasterization",
        "--ignore-gpu-blocklist",
        "--disable-gpu-memory-buffer-video-frames",
        "--disable-gpu-memory-buffer-compositor-resources",
    });
    flags.push_back("--num-raster-threads=" + std::to_string(budget.raster_threads));
    flags.push_back("--gpu-disk-cache-size-kb=" + std::to_string(budget.gpu_cache_kb));
    flags.push_back("--force-gpu-mem-available-mb=" + std::to_string(budget.gpu_mb));
    flags.push_back("--force-gpu-mem-discardable-limit-mb=" + std::to_string(budget.gpu_mb / 2));
}

bool Exists(const std::string &path) {
    return !path.empty() && access(path.c_str(), F_OK) == 0;
}

bool MakeDirectory(const std::string &path, mode_t mode) {
    if (path.empty())
        return false;
    if (mkdir(path.c_str(), mode) != 0 && errno != EEXIST)
        return false;
    struct stat info;
    return stat(path.c_str(), &info) == 0 && S_ISDIR(info.st_mode);
}

bool MakeOneLevel(const std::string &path) {
    if (MakeDirectory(path, 0700))
        return true;
    fprintf(stderr, "yoko: %s: %s\n", path.c_str(), strerror(errno));
    return false;
}

std::string ExecutablePath(const char *argument) {
    char path[1024];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) == 0) {
        char real[1024];
        if (realpath(path, real))
            return real;
        return path;
    }
    return argument ? argument : "";
}

std::string HomeDirectory() {
    const char *home = getenv("HOME");
    return home && home[0] ? home : "";
}

bool StartsWith(const std::string &text, const char *prefix) {
    size_t length = strlen(prefix);
    return text.size() >= length && text.compare(0, length, prefix) == 0;
}

bool InstalledInApplications(const std::string &exe) {
    return StartsWith(exe, "/Applications/") ||
           StartsWith(exe, "/var/jb/Applications/") ||
           StartsWith(exe, "/var/stash/Applications/");
}

time_t PersistentDataTime(const std::string &directory) {
    const std::string paths[] = {
        directory + "/yoko.sqlite3",
        directory + "/profile/Default/Cookies",
        directory + "/profile/Default/Network/Cookies",
    };
    time_t newest = 0;
    for (const auto &path : paths) {
        struct stat info;
        if (stat(path.c_str(), &info) == 0 && info.st_mtime > newest)
            newest = info.st_mtime;
    }
    return newest;
}

std::string DataDirectory(const std::string &exe, const std::string &home) {
    if (home.empty())
        return "/tmp/yoko";

    // Keep using the existing profile when the app is moved between install
    // locations. Older builds used Library/Yoko for Applications installs
    // and Documents/Yoko for other installs; changing that path loses cookies,
    // site storage, and the browser's SQLite data.
    const std::string library = home + "/Library/Yoko";
    const std::string documents = home + "/Documents/Yoko";
    const time_t library_data = PersistentDataTime(library);
    const time_t documents_data = PersistentDataTime(documents);
    if (library_data || documents_data) {
        if (library_data > documents_data)
            return library;
        if (documents_data > library_data)
            return documents;
    }
    if (Exists(library))
        return library;
    if (Exists(documents))
        return documents;

    return InstalledInApplications(exe) ? library : documents;
}

std::string CacheDirectory(const std::string &home) {
    if (home.empty())
        return "/tmp/yoko/cache";
    return home + "/Library/Caches/com.sqmrak.yoko";
}

uint64_t PhysicalBytes() {
    uint64_t value = 0;
    size_t length = sizeof(value);
    if (sysctlbyname("hw.memsize", &value, &length, nullptr, 0) != 0)
        return 0;
    return value;
}

unsigned ActiveCores() {
    unsigned cores = 0;
    size_t length = sizeof(cores);
    if (sysctlbyname("hw.activecpu", &cores, &length, nullptr, 0) != 0 || !cores)
        return 1;
    return cores;
}

bool IsPad() {
    utsname name;
    return uname(&name) == 0 && strncmp(name.machine, "iPad", 4) == 0;
}

enum class CodeMode { kAnywhere, kJitRegion, kNone };

const char *ModeName(CodeMode mode) {
    switch (mode) {
    case CodeMode::kAnywhere: return "anywhere";
    case CodeMode::kJitRegion: return "region";
    case CodeMode::kNone: return "none";
    }
    return "none";
}

#ifndef MAP_JIT
#define MAP_JIT 0x800
#endif

void WriteCode(void *memory, int value) {
    uint32_t *code = static_cast<uint32_t *>(memory);
#if defined(__arm64__)
    code[0] = 0x52800000u | (static_cast<uint32_t>(value & 0xFFFF) << 5);
    code[1] = 0xD65F03C0u;
#elif defined(__arm__)
    code[0] = 0xE3A00000u | static_cast<uint32_t>(value & 0xFF);
    code[1] = 0xE12FFF1Eu;
#else
    code[0] = 0;
    code[1] = 0;
#endif
    sys_icache_invalidate(memory, 2 * sizeof(*code));
}

int RunCode(void *memory, int value) {
#if defined(__arm__) || defined(__arm64__)
    return reinterpret_cast<int (*)()>(memory)() == value ? 0 : 2;
#else
    (void)memory;
    (void)value;
    return 2;
#endif
}

#if defined(__arm__) && !defined(__arm64__)
int ProbeMappedRwx() {
    void *memory = mmap(nullptr, 16384, PROT_READ | PROT_WRITE | PROT_EXEC,
                        MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED)
        return 1;
    WriteCode(memory, 7);
    return RunCode(memory, 7);
}

int ProbeMadeRwx() {
    void *memory = mmap(nullptr, 16384, PROT_READ | PROT_WRITE,
                        MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED)
        return 1;
    WriteCode(memory, 9);
    if (mprotect(memory, 16384, PROT_READ | PROT_EXEC) != 0)
        return 1;
    if (RunCode(memory, 9) != 0)
        return 2;
    if (mprotect(memory, 16384, PROT_READ | PROT_WRITE) != 0)
        return 1;
    WriteCode(memory, 11);
    if (mprotect(memory, 16384, PROT_READ | PROT_EXEC) != 0)
        return 1;
    return RunCode(memory, 11);
}

#endif

void *MapJitPage() {
    return mmap(nullptr, 16384, PROT_READ | PROT_WRITE | PROT_EXEC,
                MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
}

int ProbeMappedJit() {
    void *memory = MapJitPage();
    if (memory == MAP_FAILED)
        return 1;
    WriteCode(memory, 13);
    return RunCode(memory, 13);
}

/* isolate a rejected executable mapping so a fault cannot trap the browser */
constexpr int kForkDenied = -4;

int RunProbeInChild(int (*probe)()) {
    pid_t child = fork();
    if (child < 0)
        return errno == EPERM || errno == EACCES ? kForkDenied : -3;
    if (child == 0) {
        int result = probe();
        _exit(result & 0x7f);
    }
    for (int waited = 0; waited < 1000000;) {
        int status = 0;
        pid_t done = waitpid(child, &status, WNOHANG);
        if (done == child) {
            if (WIFEXITED(status))
                return WEXITSTATUS(status) == 0 ? 0 : 1;
            return 2;
        }
        if (done < 0 && errno != EINTR)
            return -3;
        // Short probes can exit well before the first millisecond.
        const int delay = waited < 1000 ? 125 : 1000;
        usleep(delay);
        waited += delay;
    }
    kill(child, SIGKILL);
    int status = 0;
    while (waitpid(child, &status, 0) < 0) {
        if (errno != EINTR)
            return -3;
    }
    return -2;
}

CodeMode ProbeCode() {
#if defined(__arm64__)
    // gin reserves V8 code through MAP_JIT on arm64, even when plain RWX works
    int result = RunProbeInChild(&ProbeMappedJit);
    if (result != kForkDenied)
        return result == 0 ? CodeMode::kJitRegion : CodeMode::kNone;

    // the sandbox can deny fork even when dynamic-codesigning permits MAP_JIT
    void *region = MapJitPage();
    if (region == MAP_FAILED)
        return CodeMode::kNone;
    if (munmap(region, 16384) != 0) {
        perror("yoko: release JIT probe");
        return CodeMode::kNone;
    }
    return CodeMode::kJitRegion;
#elif defined(__arm__)
    int mapped = RunProbeInChild(&ProbeMappedRwx);
    if (mapped == -3 || mapped == kForkDenied)
        return CodeMode::kNone;
    if (mapped == 0 && RunProbeInChild(&ProbeMadeRwx) == 0)
        return CodeMode::kAnywhere;
    return RunProbeInChild(&ProbeMappedJit) == 0 ? CodeMode::kJitRegion : CodeMode::kNone;
#else
    return CodeMode::kAnywhere;
#endif
}

void ReadFlags(const std::string &path, std::vector<std::string> *switches) {
    FILE *file = fopen(path.c_str(), "r");
    if (!file)
        return;
    char line[1024];
    while (fgets(line, sizeof(line), file)) {
        std::string text(line);
        while (!text.empty() &&
               (text.back() == '\n' || text.back() == '\r' || text.back() == ' '))
            text.pop_back();
        if (text.rfind("--", 0) == 0)
            switches->push_back(text);
    }
    fclose(file);
}

void RotateLogs(const std::string &data) {
    const std::string old3 = data + "/yoko.previous-3.log";
    const std::string old2 = data + "/yoko.previous-2.log";
    const std::string old1 = data + "/yoko.previous.log";
    const std::string log = data + "/yoko.log";
    rename(old2.c_str(), old3.c_str());
    rename(old1.c_str(), old2.c_str());
    rename(log.c_str(), old1.c_str());
}

}  // namespace

int YokoRun(int argc, char **argv, bool interpreter_only, YokoEntry entry) {
    std::string exe = ExecutablePath(argv[0]);
    std::string home = HomeDirectory();
    std::string data = DataDirectory(exe, home);
    std::string cache = CacheDirectory(home);
    if (!MakeOneLevel(data) || !MakeOneLevel(cache) ||
        !MakeOneLevel(data + "/profile")) {
        fprintf(stderr, "yoko: persistent storage directories are unavailable; refusing to start with a temporary profile\n");
        return 1;
    }
    fprintf(stderr, "yoko: persistent data directory %s\n", data.c_str());
    if (setenv("YOKO_DATA", data.c_str(), 1) != 0) {
        perror("yoko: YOKO_DATA");
        return 1;
    }
    setenv("YOKO_CACHES", cache.c_str(), 1);
    RotateLogs(data);

    std::vector<std::string> switches;
    switches.reserve(32);
    switches.push_back("--single-process");
    switches.push_back("--in-process-gpu");
    switches.push_back("--enable-logging");
    switches.push_back(std::string("--log-file=") + data + "/yoko.log");
    bool debug = Exists(data + "/debug") ||
        CFPreferencesGetAppBooleanValue(CFSTR("YKDebugOverlay"), kCFPreferencesCurrentApplication, nullptr);
    switches.push_back(debug ? "--log-level=0" : "--log-level=1");
    switches.push_back("--autoplay-policy=no-user-gesture-required");
    switches.push_back("--disable-lcd-text");
    switches.push_back(std::string("--user-data-dir=") + data + "/profile");
    switches.push_back(std::string("--enable-features=") + kEnabledFeatures);
    switches.push_back("--disable-back-forward-cache");

    std::string disabled_features = kDisabledFeatures;
    const uint64_t memory = PhysicalBytes();
    const unsigned cores = ActiveCores();
#if defined(__arm__) && !defined(__arm64__)
    // streaming keeps parser jobs alive alongside incoming scripts on small armv7 systems
    if (yk_small_address_space(memory))
        disabled_features += ",ScriptStreaming";
    const bool limit_sgx = yk_limit_sgx_memory(kCFCoreFoundationVersionNumber,
                                              kCFCoreFoundationVersionNumber_iOS_6_0,
                                              kCFCoreFoundationVersionNumber_iOS_7_0);
    const auto budget = yk_budget_for_page(memory, cores, 1, limit_sgx);
#else
    const size_t pool_mb = partition_alloc::internal::PartitionAddressSpace::CorePoolSize() >> 20;
    const auto budget = yk_arm64_page_budget(memory, cores, pool_mb);
#endif
    switches.push_back("--disable-features=" + disabled_features);
    AppendPageSwitches(switches, budget, Exists(data + "/nogpu"));
    switches.push_back("--disable-blink-features=AdInterestGroupAPI,Fledge");
    if (!IsPad())
        switches.push_back("--enable-blink-features=VideoFullscreenOrientationLock");
#if defined(__arm__) && !defined(__arm64__)
    switches.push_back("--disable-quic");
#endif

    CFBundleRef bundle = CFBundleGetMainBundle();
    bool interpreter = interpreter_only || (bundle && CFBundleGetValueForInfoDictionaryKey(
        bundle, CFSTR("YKInterpreterBuild")) == kCFBooleanTrue);
    const bool disabled = interpreter || yoko::JitDisabled(data);
    CodeMode mode = disabled ? CodeMode::kNone : ProbeCode();
    // a user who disabled JIT can request a fresh probe on the next launch
    const char *capability = disabled && !interpreter ? "off" : ModeName(mode);
    if (setenv("YOKO_JIT_MODE", capability, 1) != 0) {
        perror("yoko: YOKO_JIT_MODE");
        return 1;
    }
    fprintf(stderr, "yoko: code mode %s\n", capability);
    std::string js_flags;
    const bool jitless = mode == CodeMode::kNone;
    if (jitless)
        js_flags = "--jitless";
#if defined(__arm__) && !defined(__arm64__)
    else if (mode == CodeMode::kJitRegion)
        js_flags = "--jit-region-mb=64";
    // pooled V8 pages compete with shared response buffers on 32-bit iOS
    if (!js_flags.empty())
        js_flags += " ";
    // compiling regexp bytecode into armv7 code can exhaust executable pages even after the last gc
    js_flags += "--no-memory-pool --regexp-interpret-all";
    js_flags += yk_armv7_v8_flags(memory, !jitless && mode == CodeMode::kAnywhere);
#elif defined(__arm64__)
    if (!jitless)
        js_flags = yk_arm64_v8_flags(memory, cores, pool_mb);
#endif
    // local flags must not override jitless or the fixed armv7 code region
    if (!interpreter_only && mode != CodeMode::kAnywhere)
        ReadFlags(data + "/flags", &switches);
    if (!js_flags.empty())
        switches.push_back("--js-flags=" + js_flags);
    if (mode == CodeMode::kAnywhere)
        ReadFlags(data + "/flags", &switches);
    switches.push_back("about:blank");

    std::vector<const char *> arguments;
    arguments.reserve(static_cast<size_t>(argc) + switches.size() + 1);
    for (int index = 0; index < argc; ++index)
        arguments.push_back(argv[index]);
    for (const std::string &sw : switches)
        arguments.push_back(sw.c_str());
    arguments.push_back(nullptr);
    return entry(static_cast<int>(arguments.size()) - 1, arguments.data());
}
