#include "vor/models/builtin.hpp"

#include "vor/model/adapter.hpp"

#include <memory>

// One VOR_BUILT_MODEL(<arch>) line per model in VOR_MODELS, written by cmake/models.cmake. Each model's adapter
// factory is vor::models::<arch>::make_adapter(), declared here so the model's headers stay out of this file.
namespace vor::models {
#define VOR_BUILT_MODEL(arch) \
    namespace arch { std::unique_ptr<model::ModelAdapter> make_adapter(); }
#include "builtin_models.inc"
#undef VOR_BUILT_MODEL

void register_builtin_models() {
    register_model_table();
#define VOR_BUILT_MODEL(arch) \
    if (model::find_adapter(#arch) == nullptr) model::register_adapter(arch::make_adapter());
#include "builtin_models.inc"
#undef VOR_BUILT_MODEL
}

}  // namespace vor::models
