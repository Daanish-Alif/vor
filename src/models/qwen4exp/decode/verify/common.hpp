#pragma once

#include "vor/models/qwen4exp/decode/verify.hpp"
#include "vor/models/qwen4exp/kernels/exact_q80.hpp"
#include "vor/core/peer_experts.hpp"
#include "vor/models/qwen4exp/kernels/qsa.hpp"
#include <algorithm>
#include <chrono>
#include <cstring>
#include <string>

namespace vor::core::verify_detail {

constexpr float EPS = 1e-6f;
using Clock = std::chrono::steady_clock;
inline double ms_since(Clock::time_point t) { return std::chrono::duration<double, std::milli>(Clock::now() - t).count(); }

struct Bump {
    uint8_t* base = nullptr;
    uint64_t used = 0;
    template <typename T> T* take(uint64_t n) {
        T* p = base ? (T*) (base + used) : nullptr;
        used += (n * sizeof(T) + 255) & ~255ull;
        return p;
    }
};

inline bool mapped(size_t bytes, void** h, void** d) {
    if (cudaHostAlloc(h, bytes, cudaHostAllocMapped | (peer_portable() ? cudaHostAllocPortable : 0)) != cudaSuccess) return false;   // multi-GPU: portable only with a peer - the peer card writes its rows into them
    std::memset(*h, 0, bytes);
    return cudaHostGetDevicePointer(d, *h, 0) == cudaSuccess;
}

inline vor::kernels::QsaShapes shapes_of(const ModelGeometry& g) {
    vor::kernels::QsaShapes s = vor::kernels::qsa_real_shapes();
    s.n_head = g.n_head;
    s.n_head_kv = g.n_head_kv;
    s.head_dim = g.head_dim;
    s.idx_n_head = g.idx_q_heads;
    s.idx_dim = g.idx_key_dim;
    s.idx_top_k = g.idx_top_k; s.idx_block = g.idx_block; s.n_rot = g.n_rot;
    return s;
}

inline const WeightRef* need(const LayerView& v, const char* suffix, std::string& err) {
    const WeightRef* r = v.get(suffix);
    if (r == nullptr && err.empty()) err = v.name(suffix) + " is missing";
    return r;
}

// VÖR exact verify: a BF16 matrix (no native blocks) is a projection of type kExactBf16Type over its own data
inline bool exact_bf16_ref(const WeightRef* w) {
    return w != nullptr && w->native_data == nullptr && vor::kernels::exact_weights() &&
           w->kind == WeightKind::Bf16InF32 && !vor::kernels::q80x_find(w->data);
}
inline int exact_ntype(const WeightRef* w) { return exact_bf16_ref(w) ? vor::kernels::kExactBf16Type : w->native_type; }
inline const void* exact_ndata(const WeightRef* w) { return exact_bf16_ref(w) ? w->data : w->native_data; }
inline bool native_of(const WeightRef* w, const std::string& name, std::string& err) {
    if (w == nullptr) return false;
    if (exact_bf16_ref(w)) return true;
    if (w->native_data == nullptr) {
        err = "verify: " + name + " is not served natively";
        return false;
    }
    return true;
}

// The commit graph is two launches, its GDN part from 32 persistent blocks so it trickles beside the draft instead of
// filling the card
constexpr int kCommitBlocks = 32;
// the blocks of a window's GDN commit: few enough that the drafts beside it find SMs free
constexpr int kCommitSegBlocks = 128;
// the segment tables reach the device as int32 words (copy_i32_from_mapped): a row's words follow its struct's size
constexpr int64_t kSegRowWords = (int64_t) (sizeof(vor::kernels::SegRow) / sizeof(int32_t));
constexpr int64_t kQsaSegWords = (int64_t) (sizeof(vor::kernels::QsaSeg) / sizeof(int32_t));
static_assert(sizeof(vor::kernels::SegRow) % sizeof(int32_t) == 0 && sizeof(vor::kernels::QsaSeg) % sizeof(int32_t) == 0,
              "a segment table row is whole int32 words");
extern bool g_commit_async;
void note_fallback(const char* what, int a, int b);
// a batch window's GDN layers run the segmented split recurrence, where a one-row segment writes its state back in place
// and its commit is the conv history alone; Flash-Next's width keeps its own batch path
inline bool batch_gdn_in_place(int64_t n_embd) {
#if VOR_CUDA_CC >= 90
    return n_embd == 2048;
#else
    return n_embd == 2048 || n_embd == 2560 || n_embd == 5120;
#endif
}
void dense_proj(int bit, int type, const void* w, const void* xq, float* y, int n_in, int n_out, int n, void* s,
                const float* xf = nullptr);
double card_bandwidth(int dev);

}  // namespace vor::core::verify_detail
