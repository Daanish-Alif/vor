// src/program/serve/session_engine.hpp - serving a model that offers only a ModelSession.
#pragma once

#include "request.hpp"
#include "vor/model/adapter.hpp"

namespace vor::program::serve {

/// Serves until QUIT or stdin closes; returns the process exit code.
int run_session(CommonOptions& o, vor::core::ModelFile& file, const vor::model::ModelAdapter& adapter,
                vor::model::Started& started);

}  // namespace vor::program::serve
