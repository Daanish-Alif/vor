// Load the control-vector files selected by the CLI.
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

bool load_control_vectors(const Options& o, const vor::core::ModelGeometry& g, std::string& summary,
                          std::string& error);

}  // namespace vor::models::qwen4exp::cli
