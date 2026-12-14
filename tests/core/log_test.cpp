// include/vor/log.hpp: the line each level renders. The writes themselves are one call each to stderr.
#include "vor/log.hpp"

#include <cstdio>
#include <string>

namespace {

int failures = 0;

void is(const std::string& got, const std::string& want, const char* what) {
    const bool ok = got == want;
    std::printf("log %-52s %s\n", what, ok ? "ok" : "FAILED   <-- WRONG");
    if (!ok) {
        std::printf("   got  %s\n   want %s\n", got.c_str(), want.c_str());
        ++failures;
    }
}

}  // namespace

int main() {
    using vor::log::Level;
    using vor::log::render;
    is(render(Level::info, "vor generate", "session is up (engine %s)", "1.2"),
       "vor generate: session is up (engine 1.2)\n", "info keeps the tag and has no marker");
    is(render(Level::warning, "vor serve", "RAM %d MiB low", 512), "vor serve: warning: RAM 512 MiB low\n",
       "warning marker after the tag");
    is(render(Level::error, "vor generate", "cannot open %s", "x.vor"),
       "vor generate: error: cannot open x.vor\n", "error marker after the tag");
    is(render(Level::error, "vor", "kernel: %s", "bad"), "vor: error: kernel: bad\n", "a line of no area");
    is(render(Level::warning, "vor-bench", "NVML is unavailable"), "vor-bench: warning: NVML is unavailable\n",
       "a tool's own tag");
    is(render(Level::info, "vor load", "plan %s%s %llu", "copy ", "cuda1", 4096ull),
       "vor load: plan copy cuda1 4096\n", "a parsed progress line is unchanged");
    is(render(Level::info, "vor serve", "%.0f%% of %lld", 12.0, 7ll), "vor serve: 12% of 7\n", "percent signs");
    is(render(Level::info, "vor", "%s", ""), "vor: \n", "an empty message");
    const std::string longer(1500, 'x');
    is(render(Level::error, "vor generate", "%s", longer.c_str()), "vor generate: error: " + longer + "\n",
       "a message longer than the first buffer");
    is(render(Level::info, "vor serve", "two\nlines"), "vor serve: two\nlines\n", "an inner newline is kept");
    is(vor::log::line(Level::warning, "vor mtp", "text"), "vor mtp: warning: text", "line() has no newline");

    // parse() reads back what render() wrote, and the older forms
    const auto parsed = [](const std::string& l) {
        vor::log::Parsed p;
        if (!vor::log::parse(l, p)) return std::string("not a log line");
        return std::string(p.level == Level::error ? "error" : p.level == Level::warning ? "warning" : "info") + "|" +
               p.tag + "|" + p.text;
    };
    is(parsed("vor generate: error: no GPU"), "error|vor generate|no GPU", "parse: error");
    is(parsed("vor serve: warning: low RAM"), "warning|vor serve|low RAM", "parse: warning");
    is(parsed("vor load: cuda0 1 2"), "info|vor load|cuda0 1 2", "parse: info");
    is(parsed("vor: error: kernel: bad"), "error|vor|kernel: bad", "parse: no area");
    is(parsed("vor-bench: warning: NVML"), "warning|vor-bench|NVML", "parse: a tool's tag");
    is(parsed("vor error: old form"), "error|vor|old form", "parse: older error form");
    is(parsed("vor warning: old form"), "warning|vor|old form", "parse: older warning form");
    is(parsed("vor serve: no error here"), "info|vor serve|no error here", "parse: the word error is no marker");
    is(parsed("CUDA error: out of memory"), "not a log line", "parse: a line of another writer");
    is(parsed("vor (ms/window): x"), "not a log line", "parse: odd characters in the tag");
    return failures == 0 ? 0 : 1;
}
