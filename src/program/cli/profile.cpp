// src/program/cli/profile.cpp - `--profile NAME|FILE`: a versioned launch recipe (profiles/<NAME>.json) expanded into
// engine flags where it stands, so flags written after it override it.
#include "profile.hpp"

#include "vor/log.hpp"
#include "vor/platform/file.hpp"

#include <fstream>
#include <cctype>
#include <sstream>

namespace vor::program::cli {

namespace {

struct Reader {
    std::string_view s;
    size_t i = 0;
    std::string err;

    void ws() { while (i < s.size() && (s[i] == ' ' || s[i] == '\n' || s[i] == '\t' || s[i] == '\r')) ++i; }
    bool eat(char c) { ws(); if (i < s.size() && s[i] == c) { ++i; return true; } return false; }
    bool fail(const char* what) { if (err.empty()) err = std::string(what) + " at byte " + std::to_string(i); return false; }

    bool str(std::string& out) {
        ws();
        if (i >= s.size() || s[i] != '"') return fail("expected a string");
        ++i;
        out.clear();
        while (i < s.size() && s[i] != '"') {
            if (s[i] == '\\') {
                if (++i >= s.size()) break;
                const char c = s[i++];
                out += c == 'n' ? '\n' : c == 't' ? '\t' : c;   // profiles hold paths and names: no \u escapes
                continue;
            }
            out += s[i++];
        }
        if (i >= s.size()) return fail("unterminated string");
        ++i;
        return true;
    }
    // a scalar as engine words: true -> the switch alone, false -> nothing, a string or number -> one value
    bool scalar(std::string& out, int& kind) {   // kind: 0 false, 1 true, 2 value
        ws();
        if (i < s.size() && s[i] == '"') { kind = 2; return str(out); }
        if (s.substr(i, 4) == "true") { i += 4; kind = 1; return true; }
        if (s.substr(i, 5) == "false") { i += 5; kind = 0; return true; }
        const size_t b = i;
        while (i < s.size() && (std::isdigit((unsigned char) s[i]) || s[i] == '-' || s[i] == '.' || s[i] == 'e' || s[i] == 'E' || s[i] == '+')) ++i;
        if (i == b) return fail("expected a string, number or true/false");
        out.assign(s.substr(b, i - b));
        kind = 2;
        return true;
    }
    bool skip() {   // any value
        ws();
        if (i >= s.size()) return fail("unexpected end");
        if (s[i] == '"') { std::string t; return str(t); }
        if (s[i] == '{' || s[i] == '[') {
            const char close = s[i] == '{' ? '}' : ']';
            ++i;
            if (eat(close)) return true;
            do {
                if (close == '}') { std::string k; if (!str(k) || !eat(':')) return fail("expected a key"); }
                if (!skip()) return false;
            } while (eat(','));
            return eat(close) || fail("expected , or a closing bracket");
        }
        std::string t; int k = 0;
        return scalar(t, k);
    }
};

bool is_path(const std::string& v) { return v.find('/') != std::string::npos || v.find('\\') != std::string::npos; }

}  // namespace

std::string profile_path(const std::string& name) {
    if (is_path(name) || (name.size() > 5 && name.compare(name.size() - 5, 5, ".json") == 0)) return name;
    return vor::platform::install_root() + "/profiles/" + name + ".json";
}

bool profile_words(const std::string& name, std::vector<std::string>& words, std::string& error) {
    const std::string path = profile_path(name);
    std::ifstream f(path, std::ios::binary);
    if (!f) { error = "--profile " + name + ": cannot read " + path; return false; }
    std::stringstream buf;
    buf << f.rdbuf();
    const std::string text = buf.str();
    Reader r{text};
    bool saw_engine = false;
    if (!r.eat('{')) { error = "--profile " + path + ": not a JSON object"; return false; }
    if (!r.eat('}')) {
        do {
            std::string key;
            if (!r.str(key) || !r.eat(':')) break;
            if (key != "engine") { if (!r.skip()) break; continue; }
            saw_engine = true;
            if (!r.eat('{')) { r.fail("\"engine\" must be an object"); break; }
            if (r.eat('}')) continue;
            do {
                std::string flag, value;
                int kind = 0;
                if (!r.str(flag) || !r.eat(':') || !r.scalar(value, kind)) break;
                if (kind == 0) continue;
                words.push_back("--" + flag);
                if (kind == 2) {
                    // a rank list or other file named relative to the install folder (data/profiles/...)
                    if ((flag == "expert-rank-gpu" || flag == "expert-rank-ram") && !value.empty() && value[0] != '/' &&
                        !(value.size() > 1 && value[1] == ':'))
                        value = vor::platform::install_root() + "/" + value;
                    words.push_back(value);
                }
            } while (r.eat(','));
            if (r.err.empty() && !r.eat('}')) r.fail("expected , or } in \"engine\"");
        } while (r.err.empty() && r.eat(','));
        if (r.err.empty() && !r.eat('}')) r.fail("expected , or }");
    }
    if (!r.err.empty()) { error = "--profile " + path + ": " + r.err; return false; }
    if (!saw_engine) { error = "--profile " + path + ": no \"engine\" object"; return false; }
    return true;
}

bool expand_profiles(int& argc, char**& argv, std::vector<std::string>& storage, std::vector<char*>& ptrs, std::string& error) {
    bool any = false;
    for (int k = 1; k < argc; ++k) if (std::string(argv[k]) == "--profile") any = true;
    if (!any) return true;
    storage.clear();
    for (int k = 0; k < argc; ++k) {
        if (std::string(argv[k]) == "--profile") {
            if (k + 1 >= argc) { error = "--profile needs a name or a file"; return false; }
            std::vector<std::string> words;
            if (!profile_words(argv[++k], words, error)) return false;
            vor::log::info("vor", "profile %s: %zu engine words", profile_path(argv[k]).c_str(), words.size());
            storage.insert(storage.end(), words.begin(), words.end());
            continue;
        }
        storage.emplace_back(argv[k]);
    }
    ptrs.clear();
    for (std::string& w : storage) ptrs.push_back(w.data());
    ptrs.push_back(nullptr);
    argc = (int) storage.size();
    argv = ptrs.data();
    return true;
}

}  // namespace vor::program::cli
