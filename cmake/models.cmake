# The models a build contains. Adding a model is one word in VOR_BUILTIN_MODELS plus its own library under
# src/models/<arch> (named model_<arch>, in the namespace vor::models::<arch>, with make_adapter()), gated by
# `if(VOR_MODEL_<ARCH>)`. A model left out is not compiled, not linked and not registered.

# Every model that ships: the architecture ids, as `general.architecture` names them.
set(VOR_BUILTIN_MODELS qwen4exp deepseek41 qwen35 qwen35moe hy4flash inkling2 ernie55 gemma4 glm5next)

# VOR_MODELS is required, with no default: a configure that leaves it out stops and says how to set it. "all" follows
# VOR_BUILTIN_MODELS, so a build folder picks up a model added later. The cache keeps the word, not the list: a list
# would stay in the folder and leave every newer model out. A folder that already holds a value keeps it.
set(VOR_MODELS "" CACHE STRING
    "Models to build (required): all, or a semicolon list from: ${VOR_BUILTIN_MODELS}")
string(REPLACE ";" ", " _vor_valid "${VOR_BUILTIN_MODELS}")
if(NOT VOR_MODELS)
  message(FATAL_ERROR "VOR_MODELS is not set: pass -DVOR_MODELS=all to build every model, or a semicolon list "
                      "from: ${_vor_valid} (quote the list, as in \"-DVOR_MODELS=qwen4exp;deepseek41\")")
endif()
# The resolved list, as a normal variable over the cache entry for the rest of the configure.
if(VOR_MODELS STREQUAL "all")
  set(VOR_MODELS ${VOR_BUILTIN_MODELS})
endif()

list(REMOVE_DUPLICATES VOR_MODELS)
foreach(_m IN LISTS VOR_MODELS)
  if(NOT _m IN_LIST VOR_BUILTIN_MODELS)
    message(FATAL_ERROR "VOR_MODELS names '${_m}', which is not a VÖR model. Valid: all, ${_vor_valid}")
  endif()
endforeach()

foreach(_m IN LISTS VOR_BUILTIN_MODELS)
  string(TOUPPER ${_m} _up)
  if(_m IN_LIST VOR_MODELS)
    set(VOR_MODEL_${_up} ON)
  else()
    set(VOR_MODEL_${_up} OFF)
  endif()
endforeach()
message(STATUS "vor: models ${VOR_MODELS}")

# The registration list the composition root (src/models/builtin.cpp) expands, one entry per built model.
set(_vor_registrations "")
foreach(_m IN LISTS VOR_MODELS)
  string(APPEND _vor_registrations "VOR_BUILT_MODEL(${_m})\n")
endforeach()
file(CONFIGURE OUTPUT ${CMAKE_BINARY_DIR}/generated/builtin_models.inc CONTENT "${_vor_registrations}" @ONLY)

# The registry names the models in its error for a pack whose model this build left out.
string(REPLACE ";" "," _vor_known "${VOR_BUILTIN_MODELS}")
string(REPLACE ";" "," _vor_built "${VOR_MODELS}")
