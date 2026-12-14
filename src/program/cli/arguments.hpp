#pragma once

#include <optional>
#include <string>

namespace vor::program { struct CommonOptions; }
namespace vor::model { class ModelAdapter; }

namespace vor::program::cli {

// An exit code for help or an invalid argument; otherwise startup can continue.
std::optional<int> parse_options(int argc, char** argv, CommonOptions& o, const model::ModelAdapter* adapter);

}  // namespace vor::program::cli
