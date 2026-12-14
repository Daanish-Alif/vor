// VÖR exact-weights mode, verify-window (multi-token) support.
//  * exact_hc8_register: a Q8_0 matrix's own blocks split into the hc8 layout (int8 codes [rows][cols], fp16 scales
//    [rows][srow]).  Q8_0 is (fp16 d, 32 int8 q) per 32 values and hc8 is (int8 q, fp16 scale) per 32 values, so the
//    split is a lossless repack: every value d * q is the same.  The copy is registered NOT owned, so readers that
//    widen owned copies to BF16 (the prefill GEMM) never take it.
//  * gdn_ab_multi_q80: the GDN alpha/beta dots of a window from Q8_0 rows with FP32 activations and FP32
//    accumulation, then the same gate transforms as gdn_ab_multi.
#include "vor/models/qwen4exp/kernels/exact_q80.hpp"
#include "vor/models/qwen4exp/kernels/hc_fused.hpp"
#include "vor/log.hpp"

#include <cuda_fp16.h>
#include <cuda_runtime.h>

#include <algorithm>
#include <cmath>
#include <mutex>
#include <vector>
#include <string>
#include <cstdlib>

namespace vor::kernels {
namespace {

struct BlockQ80 {
    uint16_t d;
    int8_t qs[32];
};
static_assert(sizeof(BlockQ80) == 34, "Q8_0 block");

__global__ void q80_to_hc8_kernel(const BlockQ80* __restrict__ b, int rows, int cols, int srow, int8_t* __restrict__ q,
                                  uint16_t* __restrict__ s) {
    const int gpr = cols / 32;
    const int64_t i = (int64_t) blockIdx.x * blockDim.x + threadIdx.x;   // one block per thread
    if (i >= (int64_t) rows * gpr) return;
    const int r = (int) (i / gpr), g = (int) (i % gpr);
    const BlockQ80& blk = b[i];
    int8_t* dst = q + (int64_t) r * cols + (int64_t) g * 32;
#pragma unroll
    for (int k = 0; k < 32; ++k) dst[k] = blk.qs[k];
    s[(int64_t) r * srow + g] = blk.d;
}

constexpr int kAbTile = 8;

__global__ void __launch_bounds__(64) gdn_ab_q80_kernel(const float* __restrict__ x, const BlockQ80* __restrict__ wa,
                                                        const BlockQ80* __restrict__ wb, const float* __restrict__ dt,
                                                        const float* __restrict__ ssm_a, float* __restrict__ gate,
                                                        float* __restrict__ beta, int n, int h_v, int T) {
    const int row = blockIdx.x * 2 + (threadIdx.x >> 5), lane = threadIdx.x & 31;
    if (row >= 2 * h_v) return;
    const bool is_beta = row >= h_v;
    const int r = is_beta ? row - h_v : row;
    const int nb = n / 32;
    const BlockQ80* w = (is_beta ? wb : wa) + (size_t) r * nb;
    float acc[kAbTile];
#pragma unroll
    for (int t = 0; t < kAbTile; ++t) acc[t] = 0.0f;
    for (int bi = lane; bi < nb; bi += 32) {
        const BlockQ80& blk = w[bi];
        const float d = __half2float(__ushort_as_half(blk.d));
        float q[32];
#pragma unroll
        for (int k = 0; k < 32; ++k) q[k] = (float) blk.qs[k];
#pragma unroll
        for (int t = 0; t < kAbTile; ++t) {
            if (t >= T) break;
            const float* xt = x + (size_t) t * n + (size_t) bi * 32;
            float s = 0.0f;
#pragma unroll
            for (int k = 0; k < 32; ++k) s = fmaf(q[k], xt[k], s);
            acc[t] = fmaf(d, s, acc[t]);
        }
    }
#pragma unroll
    for (int t = 0; t < kAbTile; ++t) {
        if (t >= T) break;
        float a = acc[t];
        for (int o = 16; o > 0; o >>= 1) a += __shfl_xor_sync(0xffffffffu, a, o);
        if (lane != 0) continue;
        if (is_beta) {
            beta[(size_t) t * h_v + r] = 1.0f / (1.0f + __expf(-a));
        } else {
            const float v = a + dt[r];
            const float sp = v > 20.0f ? v : log1pf(__expf(v));
            gate[(size_t) t * h_v + r] = sp * ssm_a[r];
        }
    }
}

}  // namespace

namespace {
struct PendingHc8 { const void* blocks; int rows, cols, srow; int8_t* q; uint16_t* s; };
std::mutex g_pend_mu;
std::vector<PendingHc8> g_pend;
bool g_hc8_ready = true;
}  // namespace

// The Q8_0 blocks may still be queued for the start's one read pass when this runs: it allocates and registers the copy,
// and exact_hc8_finish (after the pass) fills it.  A read before then is refused (exact_hc8_ready).
bool exact_hc8_register(const void* blocks, int rows, int cols) {
    if (blocks == nullptr || rows <= 0 || cols <= 0 || cols % 32 != 0) return false;
    Hc8View v;
    if (hc8_view(blocks, v)) return v.rows == rows && v.cols == cols && !v.owned;
    int8_t* q = nullptr;
    uint16_t* s = nullptr;
    const void* key = hc8_register(static_cast<const uint16_t*>(blocks), rows, cols, &q, &s);
    if (key != blocks || q == nullptr || s == nullptr || !hc8_view(blocks, v) || v.owned) return false;
    std::lock_guard<std::mutex> lk(g_pend_mu);
    g_pend.push_back(PendingHc8{blocks, rows, cols, v.srow, q, s});
    g_hc8_ready = false;
    return true;
}

bool exact_hc8_finish() {
    std::lock_guard<std::mutex> lk(g_pend_mu);
    for (const PendingHc8& c : g_pend) {
        const int64_t n = (int64_t) c.rows * (c.cols / 32);
        q80_to_hc8_kernel<<<(unsigned) ((n + 255) / 256), 256>>>(static_cast<const BlockQ80*>(c.blocks), c.rows, c.cols,
                                                                 c.srow, c.q, c.s);
    }
    if (cudaDeviceSynchronize() != cudaSuccess) {
        vor::log::error("vor exact", "hc8 repack: %s", cudaGetErrorString(cudaGetLastError()));
        return false;
    }
    vor::log::info("vor exact", "%zu Q8_0 hyper-connection matrices split losslessly into 8-bit views", g_pend.size());
    g_pend.clear();
    g_hc8_ready = true;
    return true;
}

bool exact_hc8_ready() {
    std::lock_guard<std::mutex> lk(g_pend_mu);
    return g_hc8_ready;
}

void gdn_ab_multi_q80(const float* x, const void* w_alpha, const void* w_beta, const float* dt, const float* ssm_a,
                      float* gate, float* beta, int n_embd, int h_v, int n_tok, void* stream) {
    if (n_embd % 32 != 0 || n_tok < 1 || h_v < 1) {
        vor::log::error("vor exact", "gdn_ab_multi_q80: invalid arguments");
        std::exit(1);
    }
    const unsigned blocks = (unsigned) ((2 * h_v + 1) / 2);
    for (int t0 = 0; t0 < n_tok; t0 += kAbTile)
        gdn_ab_q80_kernel<<<blocks, 64, 0, (cudaStream_t) stream>>>(
            x + (size_t) t0 * n_embd, static_cast<const BlockQ80*>(w_alpha), static_cast<const BlockQ80*>(w_beta), dt,
            ssm_a, gate + (size_t) t0 * h_v, beta + (size_t) t0 * h_v, n_embd, h_v, std::min(kAbTile, n_tok - t0));
    const cudaError_t e = cudaGetLastError();
    if (e != cudaSuccess) {
        vor::log::error("vor exact", "gdn_ab_multi_q80: %s", cudaGetErrorString(e));
        std::exit(1);
    }
}

}  // namespace vor::kernels

namespace vor::kernels {
// VOR_EXACT_DEBUG=N: the first N probes sync and print a buffer's finite count, min, max and mean |x| (diagnostics only)
void exact_dbg(const char* what, const float* p, int64_t n, int64_t layer) {
    static const int lim = [] { const char* e = std::getenv("VOR_EXACT_DEBUG"); return e ? std::atoi(e) : 0; }();
    static int used = 0;
    if (used >= lim || p == nullptr || n <= 0) return;
    ++used;
    std::vector<float> h((size_t) n);
    cudaDeviceSynchronize();
    if (cudaMemcpy(h.data(), p, (size_t) n * 4, cudaMemcpyDeviceToHost) != cudaSuccess) {
        vor::log::info("vor exact dbg", "%s L%lld: copy failed (%s)", what, (long long) layer, cudaGetErrorString(cudaGetLastError()));
        return;
    }
    int64_t bad = 0; double mn = 1e300, mx = -1e300, ma = 0;
    for (float v : h) { if (!std::isfinite(v)) { ++bad; continue; } mn = std::min(mn, (double) v); mx = std::max(mx, (double) v); ma += std::fabs(v); }
    vor::log::info("vor exact dbg", "%s L%lld n=%lld nonfinite=%lld min=%.4g max=%.4g mean|x|=%.4g first %.6g %.6g %.6g %.6g", what, (long long) layer,
                      (long long) n, (long long) bad, mn, mx, ma / std::max<int64_t>(1, n - bad), h[0], n > 1 ? h[1] : 0.f, n > 2 ? h[2] : 0.f, n > 3 ? h[3] : 0.f);
}
}  // namespace vor::kernels

namespace vor::kernels {
namespace {
struct DbgProbe { std::string what; int64_t layer, n; float* host; };
void dbg_cb(void* p) {
    static int printed = 0;
    static const int lim = [] { const char* e = std::getenv("VOR_EXACT_DEBUG"); return e ? std::atoi(e) : 0; }();
    if (printed >= lim) return;
    ++printed;
    const DbgProbe& d = *static_cast<DbgProbe*>(p);
    int64_t bad = 0; double mn = 1e300, mx = -1e300, ma = 0;
    for (int64_t i = 0; i < d.n; ++i) { const float v = d.host[i]; if (!std::isfinite(v)) { ++bad; continue; } mn = std::min(mn, (double) v); mx = std::max(mx, (double) v); ma += std::fabs(v); }
    vor::log::info("vor exact dbg", "[replay] %s L%lld n=%lld nonfinite=%lld min=%.4g max=%.4g mean|x|=%.4g first %.5g %.5g %.5g %.5g",
                      d.what.c_str(), (long long) d.layer, (long long) d.n, (long long) bad, mn, mx, ma / std::max<int64_t>(1, d.n - bad),
                      d.host[0], d.n > 1 ? d.host[1] : 0.f, d.n > 2 ? d.host[2] : 0.f, d.n > 3 ? d.host[3] : 0.f);
}
}  // namespace
// capture-safe: the copy and the report are stream work, so a graph replays them (VOR_EXACT_DEBUG=N reports)
void exact_dbg_async(const char* what, const float* p, int64_t n, int64_t layer, void* stream) {
    static const bool on = std::getenv("VOR_EXACT_DEBUG") != nullptr;
    static int made = 0;
    if (!on || p == nullptr || n <= 0 || made >= 4096) return;
    ++made;
    auto* d = new DbgProbe{what, layer, n, nullptr};
    cudaStreamCaptureMode mode = cudaStreamCaptureModeRelaxed;
    cudaThreadExchangeStreamCaptureMode(&mode);   // a host allocation inside a capture (diagnostics only)
    const cudaError_t ae = cudaMallocHost((void**) &d->host, (size_t) n * 4);
    cudaThreadExchangeStreamCaptureMode(&mode);
    if (ae != cudaSuccess) { delete d; return; }
    cudaMemcpyAsync(d->host, p, (size_t) n * 4, cudaMemcpyDeviceToHost, (cudaStream_t) stream);
    cudaLaunchHostFunc((cudaStream_t) stream, dbg_cb, d);
}
}  // namespace vor::kernels
