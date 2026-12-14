// include/vor/core/run_settings.hpp - process-wide settings the command line sets once, before the model loads.
#pragma once

#include <atomic>

namespace vor::settings {

/// --exact-weights: serve every stored weight as it is in the pack, never re-rounded (Qwen4-35B-A3B exact packs).
inline std::atomic<bool> exact_weights{false};
/// --post-plan-mib N: the host RAM kept back for what the engine allocates after the RAM tier is planned (MiB, >= 256).
/// 0: the engine's default (2 GiB).
inline std::atomic<long long> post_plan_mib{0};

}  // namespace vor::settings
