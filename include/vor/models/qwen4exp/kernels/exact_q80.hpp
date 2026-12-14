// include/vor/models/qwen4exp/kernels/exact_q80.hpp - exact-weights mode (VOR_EXACT_WEIGHTS=1).
//
// VÖR campaign patch.  In exact mode no stored weight is ever re-rounded:
//   * a tensor the engine reads as BF16 but the source holds as GGUF Q8_0 (UD-Q8_K_XL: the hyper-connection down/inject
//     matrices, ssm_alpha/beta, output_hc_down/up) is served from its own Q8_0 blocks.  The WeightRef's `data` points
//     at the blocks and the pointer is registered here; every BF16 consumer asks `q80x_find` first.
//   * BF16 projections stay BF16 (decode: FP32 activations x BF16 weights, FP32 accumulation).
//   * no 8-bit (hc8) copy of a BF16 matrix is made.
// Activations keep the engine's computational rounding; the weights are bit-exact images of the source.
#pragma once

#include <cstddef>
#include <cstdint>

namespace vor::kernels {

/// VOR_EXACT_WEIGHTS=1 in the environment, read once.
bool exact_weights();
/// the ggml BF16 type id: the verify engine's name for a BF16 projection in exact mode (VÖR exact verify)
constexpr int kExactBf16Type = 30;
/// a Q8_0 matrix split losslessly into a (not owned) hc8 copy keyed by its blocks
bool exact_hc8_register(const void* blocks, int rows, int cols);
/// fills the copies once the start's read pass has landed the blocks; exact_hc8_ready until then is false
bool exact_hc8_finish();
bool exact_hc8_ready();
void exact_dbg_async(const char* what, const float* p, int64_t n, int64_t layer, void* stream);
void exact_dbg(const char* what, const float* p, int64_t n, int64_t layer);
/// GDN alpha/beta of a window from Q8_0 rows (FP32 activations and accumulation)
void gdn_ab_multi_q80(const float* x, const void* w_alpha, const void* w_beta, const float* dt, const float* ssm_a,
                      float* gate, float* beta, int n_embd, int h_v, int n_tok, void* stream);

/// Register `blocks` (device, GGUF Q8_0: per row cols/32 blocks of {fp16 d, int8 q[32]}) as an exact matrix.
void q80x_register(const void* blocks, int rows, int cols);
/// True when `p` is a registered exact Q8_0 matrix.
bool q80x_find(const void* p, int* rows = nullptr, int* cols = nullptr);
/// How many matrices and bytes are registered.
void q80x_stats(int* n, uint64_t* bytes);

/// y[n_out] = W[n_out][n_in] . x[n_in]; W Q8_0 blocks, x FP32, FP32 accumulation (weights exact).
void q80_gemv_f32(const float* x, const void* blocks, float* y, int64_t n_in, int64_t n_out, void* stream);
/// The BF16-MMVF call sites' dispatch: a registered Q8_0 matrix runs q80_gemv_f32, anything else bf16_gemv_fp32_mmvf.
void mmvf_any(const float* x, const uint16_t* w, float* y, int64_t n_in, int64_t n_out, void* stream);

/// Rows [row0, row0+rows) of a Q8_0 matrix as three BF16 planes hi+mid+lo whose sum is every value exactly
/// (d*q has at most 18 significant bits; three 8-bit BF16 significands hold it).  Each plane is [rows][cols].
void q80_split_bf16x3(const void* blocks, int64_t row0, int64_t rows, int64_t cols, uint16_t* hi, uint16_t* mid,
                      uint16_t* lo, void* stream);
/// out[i] = bf16_rn(fp16 in[i]) (an activation rounding, documented as computational precision).
void f16_to_bf16(const uint16_t* in, uint16_t* out, int64_t n, void* stream);
/// Self-test of the split on the device: returns the count of values hi+mid+lo != d*q over the matrix.
/// A device buffer of `n` BF16 zeros (grown on demand, never freed): the dummy a fused kernel reads in place of a matrix.
const uint16_t* exact_zero_bf16(int64_t n);
/// out[t*ldo + j] = bf16_rn(in[t*n + j]) for t < T, j < n.
void f32_to_bf16_rows(const float* in, uint16_t* out, int64_t T, int64_t n, int64_t ldo, void* stream);
/// Device scratch of at least `bytes` (grown on demand; prefill only, outside graph capture).
void* exact_scratch(size_t bytes);
int64_t q80_split_check(const void* blocks, int64_t rows, int64_t cols, void* stream);

}  // namespace vor::kernels
