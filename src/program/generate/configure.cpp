#include "run.hpp"
#include "session_model.hpp"
#include "../cli/gpu.hpp"
#include "../cli/startup.hpp"

#include "vor/log.hpp"
#include "vor/model/adapter.hpp"
#include "vor/models/builtin.hpp"
#include "vor/program/gpu_select.hpp"
#include "vor/program/options.hpp"

#include <memory>
#include <optional>
#include <vector>

namespace vor::program::generate {

namespace cli = vor::program::cli;

int run(int argc, char** argv) {
    vor::models::register_builtin_models();
    std::unique_ptr<vor::program::CommonOptions> options;
    const vor::model::ModelAdapter* adapter = nullptr;
    if (const auto code = cli::start(argc, argv, options, adapter)) return *code;
    vor::program::CommonOptions& common = *options;
    // ---- the GPUs: chosen before any CUDA call, which then sees only them, the main card as device 0
    std::vector<vor::program::GpuCard> chosen_cards;
    if (const auto code = cli::select_gpus(common, chosen_cards, adapter)) return *code;
    // ---- where every loader reads from: the sections of the .vor file
    if (const auto code = cli::prepare_model_process(common)) return *code;
    if (adapter == nullptr) {
        vor::log::error("vor generate", "--model FILE.vor is required");
        return 2;
    }
    if (const std::optional<int> code = adapter->run(common, chosen_cards)) return *code;
    return run_session_model(common, *adapter);
}

}
