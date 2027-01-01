#ifndef YOKO_IOS_CORE_YK_PERFORMANCE_H
#define YOKO_IOS_CORE_YK_PERFORMANCE_H

#include <atomic>
#include <stdint.h>

namespace yoko {

enum Tier { Baseline, Maglev, TurboFan, RegExp, TierCount };
enum Phase { Collection, Style, Layout, PhaseCount };

/* renderer and UI threads share one image, including on iOS 5 */
inline std::atomic<unsigned> compiled[TierCount] = {};
inline std::atomic<unsigned> jit_state{0};
inline std::atomic<bool> measuring{false};
inline std::atomic<unsigned> micros[PhaseCount] = {};
inline std::atomic<unsigned> collections{0};
inline std::atomic<unsigned> video_frames{0};
inline std::atomic<unsigned> video_drops{0};

inline void RecordCode(Tier tier) {
    compiled[tier].fetch_add(1, std::memory_order_relaxed);
}

inline void RecordTime(Phase phase, uint64_t elapsed_us) {
    micros[phase].fetch_add(static_cast<unsigned>(elapsed_us), std::memory_order_relaxed);
    if (phase == Collection)
        collections.fetch_add(1, std::memory_order_relaxed);
}

}  // namespace yoko

#endif
