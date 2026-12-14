// Load the opt-in Looped-Qwen4-35B-A3B sidecar adapter.
#pragma once

#include "vor/models/qwen4exp/shared_names.hpp"
#include <string>

namespace vor::core {
struct ModelGeometry;
}

namespace vor::models::qwen4exp {
struct Options;
}

namespace vor::models::qwen4exp::cli {

bool load_loop_adapter(const Options& o, const vor::core::ModelGeometry& g, std::string& error);

}  // namespace vor::models::qwen4exp::cli
