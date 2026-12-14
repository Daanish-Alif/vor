#pragma once
#include "vor/model/adapter.hpp"

namespace vor::models::deepseek41 {
std::unique_ptr<model::ModelAdapter> make_adapter();
void pretok_joyai(const char* text, size_t size, std::vector<size_t>& ends);
}
