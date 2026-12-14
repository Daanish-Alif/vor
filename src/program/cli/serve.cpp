#include "serve.hpp"

#include "vor/log.hpp"
#include "vor/platform/file.hpp"
#include "vor/platform/process.hpp"
#include "vor/platform/system.hpp"

#include <cerrno>
#include <cstdlib>
#include <cstring>

namespace vor::program::cli {

/// `vor serve --config FILE` or `vor serve MODEL.vor [--python PY] [server args...]`: runs the Python server
/// over this binary.  The server gets `--engine-bin` and the arguments with their model and config paths made absolute;
/// a MODEL.vor argument stands for `--model MODEL.vor`.
/// Only returns on failure.
int serve_subcommand(int argc, char** argv) {
    std::string python;
    std::vector<std::string> extra;
    bool have_model = false;
    // the working directory changes below: the paths the server reads must not depend on it
    auto absolute = [](const std::string& path) {
        std::string real;
        if (!vor::platform::absolute_path(path, real)) {
            vor::log::error("vor serve", "cannot open %s", path.c_str());
            std::exit(1);
        }
        return real;
    };
    for (int i = 2; i < argc; ++i) {
        const std::string a = argv[i];
        auto value = [&]() -> std::string {
            if (i + 1 >= argc) { vor::log::error("vor serve", "%s needs a value", a.c_str()); std::exit(2); }
            return argv[++i];
        };
        // the `--config=FILE` and `--model=FILE` spellings take the same path handling as the two-word forms
        auto joined = [&](const char* flag) -> const char* {
            const size_t n = std::strlen(flag);
            return a.size() > n && a.compare(0, n, flag) == 0 && a[n] == '=' ? a.c_str() + n + 1 : nullptr;
        };
        if (const char* v = joined("--model")) { extra.insert(extra.end(), {"--model", absolute(v)}); have_model = true; }
        else if (const char* v = joined("--config")) extra.insert(extra.end(), {"--config", absolute(v)});
        else if (a == "--python") python = value();
        else if (a == "--model") { extra.insert(extra.end(), {a, absolute(value())}); have_model = true; }
        else if (a == "--config") extra.insert(extra.end(), {a, absolute(value())});
        // only the first argument can be MODEL.vor; a later bare word is the value of the option before it
        else if (i == 2 && !have_model && !a.empty() && a[0] != '-') { extra.insert(extra.end(), {"--model", absolute(a)}); have_model = true; }
        else extra.push_back(a);
    }
    if (extra.empty()) {
        vor::log::error("vor", "usage: vor serve --config FILE | MODEL.vor [--python PY] [server args...]");
        return 2;
    }
    const std::string exe = vor::platform::module_path();
    if (exe.empty()) { vor::log::error("vor serve", "cannot find this binary"); return 1; }
    const std::string src_dir = vor::platform::install_root();
    if (src_dir.empty()) { vor::log::error("vor serve", "cannot find the directory above this binary"); return 1; }
    if (python.empty()) python = vor::platform::python_interpreter(src_dir);
    if (vor::platform::set_working_dir(src_dir) != 0) {
        vor::log::error("vor serve", "cannot enter %s", src_dir.c_str());
        return 1;
    }
    std::vector<std::string> args = {python, "-m", "serve.server", "--engine-bin", exe};
    args.insert(args.end(), extra.begin(), extra.end());
    // Does not return when it works. Windows has no exec, so this process waits for the server and ends with the
    // server's exit code. Reaching the line below means the server never started, and errno says why.
    vor::platform::exec_replacing(args);
    vor::log::error("vor serve", "cannot run %s: %s", python.c_str(), std::strerror(errno));
    return 1;
}

/// `vor profiles [show NAME | use NAME] [--config FILE]`: the launch profiles (serve/profiles.py). Only returns on
/// failure.
int profiles_subcommand(int argc, char** argv) {
    std::string python;
    std::vector<std::string> extra;
    for (int i = 2; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--python" && i + 1 < argc) python = argv[++i];
        else if (a == "--config" && i + 1 < argc) {
            std::string real;
            if (!vor::platform::absolute_path(argv[++i], real)) {
                vor::log::error("vor profiles", "cannot open %s", argv[i]);
                return 1;
            }
            extra.insert(extra.end(), {"--config", real});
        } else extra.push_back(a);
    }
    const std::string src_dir = vor::platform::install_root();
    if (src_dir.empty()) { vor::log::error("vor profiles", "cannot find the directory above this binary"); return 1; }
    if (python.empty()) python = vor::platform::python_interpreter(src_dir);
    if (vor::platform::set_working_dir(src_dir) != 0) {
        vor::log::error("vor profiles", "cannot enter %s", src_dir.c_str());
        return 1;
    }
    std::vector<std::string> args = {python, "-m", "serve.profiles"};
    args.insert(args.end(), extra.begin(), extra.end());
    vor::platform::exec_replacing(args);
    vor::log::error("vor profiles", "cannot run %s: %s", python.c_str(), std::strerror(errno));
    return 1;
}

}  // namespace vor::program::cli
