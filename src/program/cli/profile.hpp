// src/program/cli/profile.hpp - `--profile NAME|FILE`: a launch recipe expanded into engine flags.
#pragma once

#include <string>
#include <vector>

namespace vor::program::cli {

/// The file a profile name stands for: a path (or a .json name) as given, else <install>/profiles/NAME.json.
std::string profile_path(const std::string& name);

/// The engine words of a profile's "engine" object: true -> the switch, false -> nothing, a value -> flag and value.
/// Relative rank-list paths are taken from the install folder.  False with `error` set when unreadable or malformed.
bool profile_words(const std::string& name, std::vector<std::string>& words, std::string& error);

/// Replaces each `--profile X` in argv by X's engine words, in place, so flags after it override it.  `storage` and
/// `ptrs` keep the new argv alive.  Unchanged when there is no --profile.
bool expand_profiles(int& argc, char**& argv, std::vector<std::string>& storage, std::vector<char*>& ptrs, std::string& error);

}  // namespace vor::program::cli
