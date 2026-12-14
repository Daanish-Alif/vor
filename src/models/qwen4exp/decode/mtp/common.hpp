#pragma once

#include "vor/models/qwen4exp/decode/mtp.hpp"
#include "vor/models/qwen4exp/decode/conversation_snapshot.hpp"
#include "vor/models/qwen4exp/decode/verify.hpp"
#include "vor/core/diag.hpp"
#include "vor/core/draft_cum.hpp"
#include "vor/models/qwen4exp/decode/kv_arena.hpp"
#include "vor/core/loader.hpp"
#include "vor/core/load_progress.hpp"
#include "vor/core/on_device.hpp"

#include "vor/models/qwen4exp/decode/native_head.hpp"
#include "vor/core/peer_experts.hpp"
#include "vor/platform/file.hpp"
#include "vor/platform/memory.hpp"
#include "vor/kernels/bf16_gemv.hpp"
#include "vor/kernels/cpu/expert.hpp"
#include "vor/models/qwen4exp/geometry.hpp"
#include "vor/kernels/elementwise.hpp"
#include "vor/models/qwen4exp/kernels/fused_gr.hpp"
#include "vor/models/qwen4exp/kernels/gr.hpp"
#include "vor/models/qwen4exp/kernels/hc_fused.hpp"
#include "vor/models/qwen4exp/kernels/kv_q4.hpp"
#include "vor/models/qwen4exp/kernels/kv_q8.hpp"
#include "vor/models/qwen4exp/kernels/native_moe.hpp"
#include "vor/kernels/native_mmvq.hpp"
#include "vor/models/qwen4exp/kernels/native_qsa.hpp"
#include "vor/models/qwen4exp/kernels/native_rope.hpp"
#include "vor/models/qwen4exp/kernels/native_router.hpp"
#include "vor/models/qwen4exp/kernels/qsa.hpp"
#include "vor/models/qwen4exp/kernels/qsa_decode_attn.hpp"
#include "vor/models/qwen4exp/kernels/qsa_dec_attn.hpp"
#include "vor/models/qwen4exp/kernels/qsa_dec_fused.hpp"
#include "vor/models/qwen4exp/kernels/q5k_head.hpp"
#include "vor/models/qwen4exp/kernels/q6k_head.hpp"
#include "vor/models/qwen4exp/kernels/q80_proxy.hpp"
#include "vor/kernels/quantize_act.hpp"
#include "vor/models/qwen4exp/kernels/rope.hpp"
#include "vor/models/qwen4exp/kernels/router_top10.hpp"
#include "vor/models/qwen4exp/kernels/s2_expert_grouped.hpp"
#include "vor/kernels/sampler.hpp"
#include "vor/models/qwen4exp/kernels/shared_expert.hpp"
#include "vor/models/qwen4exp/kernels/verify_kernels.hpp"
#include "vor/models/qwen4exp/kernels/ngram.hpp"
#include "vor/models/qwen4exp/kernels/dense_tc.hpp"
#include "vor/kernels/pdl.hpp"

#include <memory>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <fstream>
#include <optional>
#include <sstream>
#include <vector>
#include "vor/platform/compiler.hpp"
#include "vor/log.hpp"


namespace vor::core::mtp_detail {

constexpr float EPS = 1e-6f;
constexpr int GGML_Q8_0 = 8;
using Clock = std::chrono::steady_clock;

// spare rows the draft head carries after the base rows, for the head rows of tokens the subset lacks
constexpr int64_t kDraftCtxRows = 512;
// of them, the rows a prompt's tokens may take: the rest stay free for the reply's own
constexpr int64_t kDraftCtxPromptRows = 384;
// the rows the target's candidates leave free for the reply's own picks
constexpr int64_t kDraftCtxPickRows = 64;

double ms_since(Clock::time_point t);
vor::kernels::QsaShapes shapes_of(const ModelGeometry& g);
bool read_file(const FileRange& r, std::vector<uint8_t>& out);

}
