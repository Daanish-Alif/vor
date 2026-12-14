// include/vor/models/qwen4exp/shared_names.hpp - this model's namespaces see the shared server's and tools' names.
#pragma once

namespace vor::program {
namespace cli {}
namespace serve {}
namespace tokenizer {}
}  // namespace vor::program

namespace vor::models::qwen4exp {
using namespace vor::program;
namespace cli { using namespace vor::program::cli; }
namespace serve { using namespace vor::program::serve; }
namespace tokenizer { using namespace vor::program::tokenizer; }
}  // namespace vor::models::qwen4exp
