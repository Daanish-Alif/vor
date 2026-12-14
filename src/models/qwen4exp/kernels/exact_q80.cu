// src/models/qwen4exp/kernels/exact_q80.cu - exact-weights mode; see exact_q80.hpp.  (VÖR campaign patch.)
#include "vor/core/run_settings.hpp"
#include "vor/models/qwen4exp/kernels/exact_q80.hpp"
#include "vor/kernels/bf16_gemv.hpp"
#include "vor/log.hpp"

#include <cuda_fp16.h>
#include <cuda_runtime.h>

#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>

namespace vor::kernels {
namespace {

struct Q80Mat { int rows, cols; };
std::mutex g_mu;
std::map<const void*, Q80Mat> g_q80x;

constexpr int QK = 32;
constexpr int QB = 34;   // fp16 d + 32 int8

__device__ __forceinline__ float ld_d(const uint8_t* b) {
    const uint16_t h = (uint16_t) b[0] | ((uint16_t) b[1] << 8);
    return __half2float(__ushort_as_half(h));
}

// one warp per output row; lanes stride over the row's blocks
__global__ void q80_gemv_f32_kernel(const float* __restrict__ x, const uint8_t* __restrict__ w, float* __restrict__ y,
                                    int n_in, int n_out) {
    const int warp = (int) ((blockIdx.x * blockDim.x + threadIdx.x) >> 5), lane = threadIdx.x & 31;
    if (warp >= n_out) return;
    const int nb = n_in / QK;
    const uint8_t* row = w + (size_t) warp * nb * QB;
    float acc = 0.0f;
    for (int b = lane; b < nb; b += 32) {
        const uint8_t* blk = row + (size_t) b * QB;
        const float d = ld_d(blk);
        const int8_t* q = (const int8_t*) (blk + 2);
        const float* xb = x + (size_t) b * QK;
        float s = 0.0f;
#pragma unroll
        for (int j = 0; j < QK; ++j) s = fmaf((float) q[j], xb[j], s);
        acc = fmaf(d, s, acc);
    }
#pragma unroll
    for (int o = 16; o > 0; o >>= 1) acc += __shfl_xor_sync(0xffffffffu, acc, o);
    if (lane == 0) y[warp] = acc;
}

__device__ __forceinline__ uint16_t bf16_rn(float f) {
    uint32_t u = __float_as_uint(f);
    const uint32_t r = 0x7FFFu + ((u >> 16) & 1u);
    return (uint16_t) ((u + r) >> 16);
}
__device__ __forceinline__ float bf16f(uint16_t h) { return __uint_as_float((uint32_t) h << 16); }

__global__ void q80_split_kernel(const uint8_t* __restrict__ w, int64_t row0, int64_t rows, int64_t cols, uint16_t* hi,
                                 uint16_t* mid, uint16_t* lo, unsigned long long* bad) {
    const int64_t i = (int64_t) blockIdx.x * blockDim.x + threadIdx.x, n = rows * cols;
    if (i >= n) return;
    const int64_t r = i / cols, c = i % cols, nb = cols / QK;
    const uint8_t* blk = w + ((size_t) (row0 + r) * nb + c / QK) * QB;
    const float v = ld_d(blk) * (float) ((const int8_t*) (blk + 2))[c % QK];   // exact in FP32
    const uint16_t a = bf16_rn(v);
    const float r1 = v - bf16f(a);                                             // exact (Sterbenz-type)
    const uint16_t m = bf16_rn(r1);
    const float r2 = r1 - bf16f(m);
    const uint16_t l = bf16_rn(r2);
    if (hi) { hi[i] = a; mid[i] = m; lo[i] = l; }
    if (bad && (r2 - bf16f(l)) != 0.0f) atomicAdd(bad, 1ull);
}

__global__ void f16_to_bf16_kernel(const uint16_t* in, uint16_t* out, int64_t n) {
    const int64_t i = (int64_t) blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) out[i] = bf16_rn(__half2float(__ushort_as_half(in[i])));
}

__global__ void f32_to_bf16_rows_kernel(const float* in, uint16_t* out, int64_t T, int64_t n, int64_t ldo) {
    const int64_t i = (int64_t) blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= T * n) return;
    const int64_t t = i / n, j = i % n;
    out[t * ldo + j] = bf16_rn(in[i]);
}

void* g_zero = nullptr; int64_t g_zero_n = 0;
void* g_scr = nullptr; size_t g_scr_n = 0;
}  // namespace

const uint16_t* exact_zero_bf16(int64_t n) {
    std::lock_guard<std::mutex> lk(g_mu);
    if (n > g_zero_n) {
        void* p = nullptr;
        if (cudaMalloc(&p, (size_t) n * 2) != cudaSuccess || cudaMemset(p, 0, (size_t) n * 2) != cudaSuccess) {
            vor::log::error("vor exact", "no VRAM for a %lld-value zero dummy", (long long) n);
            std::exit(1);
        }
        g_zero = p; g_zero_n = n;   // the old one stays: a recorded launch may still read it
    }
    return (const uint16_t*) g_zero;
}

void* exact_scratch(size_t bytes) {
    std::lock_guard<std::mutex> lk(g_mu);
    if (bytes > g_scr_n) {
        cudaDeviceSynchronize();
        if (g_scr) cudaFree(g_scr);
        g_scr = nullptr; g_scr_n = 0;
        if (cudaMalloc(&g_scr, bytes) != cudaSuccess) {
            vor::log::error("vor exact", "no VRAM for %zu B of exact scratch", bytes);
            std::exit(1);
        }
        g_scr_n = bytes;
    }
    return g_scr;
}

void f32_to_bf16_rows(const float* in, uint16_t* out, int64_t T, int64_t n, int64_t ldo, void* stream) {
    if (T <= 0 || n <= 0) return;
    f32_to_bf16_rows_kernel<<<(unsigned) ((T * n + 255) / 256), 256, 0, (cudaStream_t) stream>>>(in, out, T, n, ldo);
}

bool exact_weights() {
    static const bool on = [] {
        const bool v = vor::settings::exact_weights.load();
        if (v) vor::log::info("vor exact", "exact-weights mode: no stored weight is re-rounded");
        return v;
    }();
    return on;
}

void q80x_register(const void* blocks, int rows, int cols) {
    std::lock_guard<std::mutex> lk(g_mu);
    g_q80x[blocks] = Q80Mat{rows, cols};
}

bool q80x_find(const void* p, int* rows, int* cols) {
    if (p == nullptr) return false;
    std::lock_guard<std::mutex> lk(g_mu);
    const auto it = g_q80x.find(p);
    if (it == g_q80x.end()) return false;
    if (rows) *rows = it->second.rows;
    if (cols) *cols = it->second.cols;
    return true;
}

void q80x_stats(int* n, uint64_t* bytes) {
    std::lock_guard<std::mutex> lk(g_mu);
    uint64_t b = 0;
    for (const auto& kv : g_q80x) b += (uint64_t) kv.second.rows * (kv.second.cols / QK) * QB;
    if (n) *n = (int) g_q80x.size();
    if (bytes) *bytes = b;
}

void q80_gemv_f32(const float* x, const void* blocks, float* y, int64_t n_in, int64_t n_out, void* stream) {
    if (n_in % QK != 0) {
        vor::log::error("vor exact", "q80_gemv_f32: n_in %lld is not whole Q8_0 blocks", (long long) n_in);
        std::exit(1);
    }
    const int threads = 256, warps = threads / 32;
    q80_gemv_f32_kernel<<<(unsigned) ((n_out + warps - 1) / warps), threads, 0, (cudaStream_t) stream>>>(
        x, (const uint8_t*) blocks, y, (int) n_in, (int) n_out);
}

void mmvf_any(const float* x, const uint16_t* w, float* y, int64_t n_in, int64_t n_out, void* stream) {
    int rows = 0, cols = 0;
    if (q80x_find(w, &rows, &cols)) {
        if (rows != n_out || cols != n_in) {
            vor::log::error("vor exact", "mmvf_any: Q8_0 matrix is %d x %d, the product wants %lld x %lld", rows, cols,
                               (long long) n_out, (long long) n_in);
            std::exit(1);
        }
        q80_gemv_f32(x, w, y, n_in, n_out, stream);
        return;
    }
    bf16_gemv_fp32_mmvf(x, w, y, n_in, n_out, stream);
}

void q80_split_bf16x3(const void* blocks, int64_t row0, int64_t rows, int64_t cols, uint16_t* hi, uint16_t* mid,
                      uint16_t* lo, void* stream) {
    const int64_t n = rows * cols;
    if (n <= 0) return;
    q80_split_kernel<<<(unsigned) ((n + 255) / 256), 256, 0, (cudaStream_t) stream>>>((const uint8_t*) blocks, row0, rows,
                                                                                       cols, hi, mid, lo, nullptr);
}

void f16_to_bf16(const uint16_t* in, uint16_t* out, int64_t n, void* stream) {
    if (n <= 0) return;
    f16_to_bf16_kernel<<<(unsigned) ((n + 255) / 256), 256, 0, (cudaStream_t) stream>>>(in, out, n);
}

int64_t q80_split_check(const void* blocks, int64_t rows, int64_t cols, void* stream) {
    unsigned long long* d = nullptr;
    if (cudaMalloc(&d, sizeof *d) != cudaSuccess) return -1;
    cudaMemsetAsync(d, 0, sizeof *d, (cudaStream_t) stream);
    const int64_t n = rows * cols;
    q80_split_kernel<<<(unsigned) ((n + 255) / 256), 256, 0, (cudaStream_t) stream>>>((const uint8_t*) blocks, 0, rows, cols,
                                                                                       nullptr, nullptr, nullptr, d);
    unsigned long long h = 0;
    cudaMemcpyAsync(&h, d, sizeof h, cudaMemcpyDeviceToHost, (cudaStream_t) stream);
    cudaStreamSynchronize((cudaStream_t) stream);
    cudaFree(d);
    return (int64_t) h;
}

}  // namespace vor::kernels
