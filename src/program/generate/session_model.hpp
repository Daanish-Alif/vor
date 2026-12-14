#pragma once

#include "vor/model/adapter.hpp"
#include "vor/program/options.hpp"

namespace vor::program::generate {

/// A model served through its sessions, to its exit code.
int run_session_model(vor::program::CommonOptions& o, const vor::model::ModelAdapter& adapter);

}  // namespace vor::program::generate
